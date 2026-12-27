### Fixed

- A command that waits for an approval is read once, the way a shell reads its quotes. An
  apostrophe in a comment or in a text no longer leaves a later secret in view. A cookie of more
  than one part is also hidden in a program (`headers={'Cookie': 'sid=...; lang=ko'}`) and in a
  JSON body, and so is a token written `1|...` in every program that gets a header. A name that
  only looks like a secret stays, as the namespace in `kubectl -n sk-prod delete pod web-0` and
  the volume in `docker run -v cookie:/data`. What can be a value or a program stays in view.
- A question, an attached file and the copy that a reviewer reads keep the words around a secret,
  as in `Authorization: Bearer [REDACTED] returns 401. Should I rotate the key?`. The value is also
  hidden behind a name in bold or in JSON (`{"Cookie": "a=b"}`) and in a printed request with a
  written `\r\n`. A key of letters only reads like a word there and now stays in view
  (`X-Api-Key: hunter`).
- `masc_ask` refuses a question when two of its choices read the same after their secrets are
  masked.
