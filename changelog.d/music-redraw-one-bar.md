### Performance

- A key that edits a note in the score of Music Studio draws only the bar of that note again. It used to draw the whole row, which took about 30 ms for a dense guitar part.

### Changed

- The bars of a row stay in place while a note in one of them gets an accidental or moves. A bar takes its width in steps, so a small change no longer shifts its neighbors.
