// The studio sends only the finished picture and JPEG quality.
let surface;
self.onmessage = async ({ data: { frame, quality } }) => {
  try {
    try {
      surface ??= new OffscreenCanvas(frame.width, frame.height)
        .getContext("2d", { alpha: false, willReadFrequently: true });
      surface.drawImage(frame, 0, 0);
    } finally {
      frame.close();
    }
    self.postMessage(await surface.canvas.convertToBlob({ type: "image/jpeg", quality }));
  } catch {
    self.postMessage(null);
  }
};
