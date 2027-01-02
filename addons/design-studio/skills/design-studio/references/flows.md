# A path through drafts

`design_flow` saves a named sequence of interactions for a numbered draft, with a comment on each step. People play it
on the board.

Give each control that the path uses a unique HTML `id`: a `summary` inside `details`, or a checkbox or a radio with a
label. A button or a link can lead to another numbered draft of the same design at the same frame. The first draft and
every destination need a finished page and a picture at that frame. If the drawing of one failed or still goes on, get it
drawn before you save the path.

```
design_flow {"previous":0,"flow":{"format":"masc.design-flow/v1","design":"slow-bread","draft":1,"frame":"390","name":"Choose bread","steps":[{"kind":"open","target":{"kind":"id","id":"menu"},"label":"Open the menu"},{"kind":"go","target":{"kind":"id","id":"loaf"},"to":2,"motion":"fade","label":"Choose a loaf"}]}}
```

| `kind` of a step | For |
|---|---|
| `open`, `close` | A `summary` |
| `check`, `uncheck` | A checkbox. A radio has `check` alone |
| `go` | A button or a link, with the number of the next draft in `to` and a `motion`: `cut`, `fade` or `slide` |

- The board can record a target of the kind `control`, with the hash of the page and an index counted from zero. Keep the
  two together. The hash is that of the page as it was drawn, so the index cannot be guessed from what you wrote.
- `design_read` with `"of": "slow-bread/1"` and `"what": "flows"` has the revisions and their comments. Save a change with
  the last revision of that name as `previous`. Saving does not try the steps.
- A file that the board exports holds the flow with its revision. Pass it on as it is, with the comments. Bringing such a
  file in writes nothing until the person saves it.
- Only the Keeper of the design and those that were let in read or save these records. They stay out of releases.
