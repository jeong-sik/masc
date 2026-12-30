// One session owns one optional worker. The station requests one picture
// at a time. A failed worker retries the current picture on the canvas and
// stays off for the rest of this session.
export function pictureEncoder(canvas, quality, separate, report) {
  let worker = null;
  let pending = null;
  let timer;
  let started = false;
  let closed = false;

  function finish(blob) {
    const resolve = pending;
    pending = null;
    clearTimeout(timer);
    resolve?.(blob);
  }

  function release() {
    worker?.terminate();
    worker = null;
    finish(null);
  }

  function fallback() {
    if (!separate || closed) return;
    separate = false;
    release();
    report("fallback");
  }

  function launch() {
    worker = new Worker(new URL("./jpeg.js", import.meta.url), { name: "studio-jpeg" });
    worker.onerror = event => {
      event.preventDefault();
      fallback();
    };
    worker.onmessageerror = fallback;
    worker.onmessage = event => {
      if (!pending || closed) return;
      const file = event.data;
      if (!(file instanceof Blob) || file.type !== "image/jpeg" || !file.size) return fallback();
      if (!started) {
        started = true;
        report("separate");
      }
      finish(file);
    };
  }

  async function submit() {
    try {
      if (!worker) launch();
      const frame = await createImageBitmap(canvas);
      if (!worker || !pending) {
        frame.close();
        return;
      }
      try {
        worker.postMessage({ frame, quality }, [frame]);
      } catch {
        frame.close();
        fallback();
      }
    } catch {
      fallback();
    }
  }

  return {
    async encode() {
      if (closed) return null;
      if (pending) throw new Error("Another picture is still encoding");
      if (separate) {
        const result = await new Promise(resolve => {
          pending = resolve;
          // Leave time for the normal export within the sender's deadline.
          timer = setTimeout(fallback, 500);
          void submit();
        });
        if (closed) return null;
        if (result) return result;
      }
      return new Promise(resolve =>
        canvas.toBlob(file => resolve(closed ? null : file), "image/jpeg", quality));
    },
    close() {
      closed = true;
      release();
    },
  };
}
