### Performance

- A Keeper with an untried, callable alternative now passes over a full HTTP
  provider before sending its first generation request. The last candidate
  waits for a slot. A turn that has already started using the model keeps
  its normal queue for follow-up calls.
