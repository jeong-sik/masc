### Exempt

- Test only: `test_http_reqd_relay` "keeps a stream open after a rejected response" decodes the chunked body and checks its payload and last chunk instead of one chunk framing, because httpun sends `first` and `second` as one chunk when the connection's writer does not poll between the two writes; no behavior change (#PRNUM).
