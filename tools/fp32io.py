# Give the fp16 ChessCam models float32 inputs/outputs (the iOS ORT API has no float16 tensors).
import sys, onnx
from onnx import helper, TensorProto
for path in sys.argv[1:]:
    m = onnx.load(path); g = m.graph
    for inp in g.input:
        if inp.type.tensor_type.elem_type != TensorProto.FLOAT16: continue
        old = inp.name; new = old + '_f16'
        for n in g.node:
            for i, x in enumerate(n.input):
                if x == old: n.input[i] = new
        g.node.insert(0, helper.make_node('Cast', [old], [new], to=TensorProto.FLOAT16))
        inp.type.tensor_type.elem_type = TensorProto.FLOAT
    for out in g.output:
        if out.type.tensor_type.elem_type != TensorProto.FLOAT16: continue
        old = out.name; inner = old + '_f16'
        for n in g.node:
            for i, x in enumerate(n.output):
                if x == old: n.output[i] = inner
            for i, x in enumerate(n.input):
                if x == old: n.input[i] = inner
        g.node.append(helper.make_node('Cast', [inner], [old], to=TensorProto.FLOAT))
        out.type.tensor_type.elem_type = TensorProto.FLOAT
    onnx.checker.check_model(m); onnx.save(m, path)
    print(path, [i.name for i in g.input], [o.name for o in g.output])
