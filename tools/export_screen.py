"""Export the tsoj screen-diagram models (position + quad) to ONNX for on-device use."""
import sys
from pathlib import Path

import torch
from torch import nn

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from backend import screen_detector as sd  # noqa: E402

OUT = ROOT / "ios" / "ChessLens" / "Models"
OUT.mkdir(parents=True, exist_ok=True)


class PositionExport(nn.Module):
    """Same math as BoardRec.forward, with unfold replaced by view/permute (ONNX friendly)."""

    def __init__(self, model):
        super().__init__()
        self.m = model

    def forward(self, image):
        m = self.m
        b = image.shape[0]
        tiles = image.view(b, 3, 8, 32, 8, 32).permute(0, 2, 4, 1, 3, 5).reshape(b * 64, 3, 32, 32)
        tiles = m.tile(tiles).reshape(b, 64, -1) + m.tile_pos_embed
        full = m.full(image).reshape(b, 1, -1).expand(-1, 64, -1)
        features = m.pre_attn_dense(torch.cat((tiles, full), dim=-1))
        attention, _ = m.attention(features, features, features)
        features = m.attn_norm(features + attention)
        features = m.ffn_norm(features + m.ffn(features))
        return m.dense(features.reshape(b * 64, -1)).reshape(b, 64, 13)


def main():
    position, quad, _ = sd._models()
    x = torch.rand(1, 3, 256, 256) - 0.5
    exported = PositionExport(position).eval()
    with torch.inference_mode():
        ref = position(x)
        got = exported(x)
    print("position export max diff", float((ref - got).abs().max()))
    torch.onnx.export(exported, x, OUT / "screen_position.onnx", input_names=["image"], output_names=["scores"],
                      opset_version=17, dynamo=False)
    q = torch.rand(1, 3, 512, 512)
    torch.onnx.export(quad.eval(), q, OUT / "screen_quad.onnx", input_names=["image"], output_names=["mask"],
                      opset_version=17, dynamo=False)
    print("exported to", OUT)


if __name__ == "__main__":
    main()
