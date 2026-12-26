### Performance

- The log line of a failed tool call masks its error and arguments on a worker. An Execute command is masked before it is parsed only when the call is refused at that stage; every call used to be masked twice.
