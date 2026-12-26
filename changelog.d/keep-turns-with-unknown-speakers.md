### Fixed

- A Keeper can read a conversation containing a speaker kind it does not recognize. Each read reports the affected turns in one warning. The journal retains the original speaker until normal pruning. A copy saved in a checkpoint or archive without attribution stays unattributed after an upgrade. During compaction only a known person can supply the active request. Malformed records still fail the read.
