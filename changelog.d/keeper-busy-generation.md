### Performance

- A Keeper with an untried, callable alternative now passes over a full HTTP
  provider before counting input or sending its first generation request.
  If the alternative cannot serve, the Keeper can wait on the earlier
  account. A turn that has already started using the model keeps
  its normal queue for follow-up calls.
