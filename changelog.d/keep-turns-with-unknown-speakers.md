### Fixed

- When a Keeper reads a turn written by a version that knows another speaker kind, it keeps the conversation in order and warns that it cannot attribute that input. The stored speaker stays intact. An unattributed message cannot set the active request during compaction. Malformed records still fail the read.
