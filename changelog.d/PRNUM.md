### Exempt

- Test only: the harnessHealth and mcpClients success stubs in the TUI protocol network tests are now typed atdgen values encoded inside the GraphQL `data` envelope, and the hand-written JSON cases that remain (malformed input, error envelopes, union payloads in `__typename` wire shape) each carry a one-line reason; no runtime behavior change (#PRNUM).
