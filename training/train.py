"""Fine-tunes ChessCam's piece detector (LeYOLO medium, 480 px) on the auto-labelled photos.
Usage: .venv/bin/python train.py [baseline|train|export]"""
import sys, os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
from ultralytics import YOLO
mode = sys.argv[1] if len(sys.argv) > 1 else 'train'
dev = os.environ.get('DEV', 'mps')
if mode == 'baseline':
    m = YOLO('pieces.pt').val(data=os.environ.get('OUT', 'data') + '/data.yaml', imgsz=480, batch=8, device=dev, plots=False, verbose=False)
    print('BASELINE map50 %.4f map50-95 %.4f' % (m.box.map50, m.box.map))
elif mode == 'train':
    YOLO('pieces.pt').train(data=os.environ.get('OUT', 'data') + '/data.yaml', imgsz=480, epochs=int(os.environ.get('EPOCHS', 40)), batch=8,
                            device=dev, lr0=0.002, lrf=0.1, warmup_epochs=1, patience=0, cos_lr=True,
                            fliplr=0.5, mosaic=0.5, close_mosaic=10, degrees=3, scale=0.3,
                            project='runs', name=os.environ.get('RUN', 'ft'), exist_ok=True, plots=False, workers=0, val=False)
    m = YOLO('runs/' + os.environ.get('RUN', 'ft') + '/weights/last.pt').val(data=os.environ.get('OUT', 'data') + '/data.yaml', imgsz=480, batch=8, device=dev, plots=False, verbose=False)
    print('FINETUNED map50 %.4f map50-95 %.4f' % (m.box.map50, m.box.map))
elif mode == 'export':
    YOLO('runs/' + os.environ.get('RUN', 'ft') + '/weights/last.pt').export(format='onnx', half=False, simplify=False, opset=13, imgsz=[288, 480])
    print('EXPORTED')
