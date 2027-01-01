### Fixed

- An answer with no usable request start time could make the server ignore
  later quota or payment resets for the same account. A usage check with
  no usable request time could also hide later quota resets. The server
  now requires a finite request time to lift a stated reset early.
