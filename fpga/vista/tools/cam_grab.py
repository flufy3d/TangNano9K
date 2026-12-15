import cv2, sys, time
idx = int(sys.argv[1]) if len(sys.argv)>1 else 0
out = sys.argv[2] if len(sys.argv)>2 else 'cam.png'
backend = cv2.CAP_DSHOW
try:
    cap = cv2.VideoCapture(idx, backend)
    if not cap.isOpened(): raise RuntimeError('open')
    try: cap.set(cv2.CAP_PROP_FRAME_WIDTH, 1920); cap.set(cv2.CAP_PROP_FRAME_HEIGHT, 1080)
    except Exception: pass
    # warm up
    for i in range(8):
        ok, fr = cap.read()
        if not ok: break
        time.sleep(0.05)
    cap.release()
    if not ok: raise RuntimeError('read')
    cv2.imwrite(out, fr)
    print('saved', out, fr.shape)
except Exception as e:
    print('ERR', e); sys.exit(1)
