import cv2, sys
for backend,name in [(cv2.CAP_MSMF,'MSMF'),(cv2.CAP_DSHOW,'DSHOW')]:
    for idx in range(4):
        cap = cv2.VideoCapture(idx, backend)
        if not cap.isOpened():
            print(name, idx, 'not opened'); cap.release(); continue
        ok, fr = cap.read()
        print(name, idx, 'opened', 'read', ok, None if fr is None else fr.shape)
        cap.release()
