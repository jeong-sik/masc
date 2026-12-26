### Performance

- A row of a Keeper's decision record or turn manifest is no longer written out as text on the server's main domain. The text is made at the start of the job that appends it, and the decision record's newest row is read back from that text in the same job.
