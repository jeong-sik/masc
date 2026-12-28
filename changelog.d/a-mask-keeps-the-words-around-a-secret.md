### Fixed

- Approval requests follow shell quoting when they mask a command. An
  apostrophe in a comment or in a text no longer leaves a later secret in view. A cookie of more
  than one part is also hidden in a program (`headers={'Cookie': 'sid=...; lang=ko'}`) and in a
  JSON body, and so is a token written `1|...` in every program that gets a header. A name that
  only looks like a secret stays, as the namespace in `kubectl -n sk-prod delete pod web-0` and
  the volume in `docker run -v cookie:/data`. What can be a value or a program stays in view.
- A question, an attached file and the copy that a reviewer reads keep the words around a secret,
  as in `Authorization: Bearer [REDACTED] returns 401. Should I rotate the key?`. The value is also
  hidden behind a name in bold or in JSON (`{"Cookie": "a=b"}`) and in a printed request with a
  written `\r\n`. In prose, an API key header hides the word directly after its colon
  even if it contains only letters. This can also hide an ordinary word.
- In an approval, a Keeper question, saved tool arguments and the execution
  log, `curl -u user:password` shows the username and masks the literal
  password. A Docker user and group remain visible in the same pipeline.
- `masc_ask` refuses a question when two of its choices read the same after their secrets are
  masked.
