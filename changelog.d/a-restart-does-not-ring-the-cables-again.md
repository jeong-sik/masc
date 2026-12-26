### Fixed

- A patch cable from an add-on's output no longer rings at every start of masc. A new worker's first observation is compared with the last one its installation made before, so a cable rings after a restart only when the rows it selects changed. When that observation is gone or cannot be read, each output that selects rows rings once, as before. So does an output that is new in the package or selects other lanes than it did. A ring that was lost when the server stopped is no longer made up for by the next start: the cable rings when its rows change again.
