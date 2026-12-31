### Changed

- A walk with `browser_look` starts to open its browser when its model starts, not when the model asks for the first page. The first page no longer waits for the whole of that start. An answer that needed no page waits until the browser is ready and closed again.
