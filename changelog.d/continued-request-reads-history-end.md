### Performance

- A request that goes on after it handed over its turn, changed its runtime or
  waited for an approval now reads the end of the Keeper's saved history, as an
  ordinary turn does, instead of all of it. It still reads the whole history
  when the end cannot tell what the turn needs, and when an approval's outcome
  is added to it.
