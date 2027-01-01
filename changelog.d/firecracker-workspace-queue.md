### Changed

- When all Firecracker slots are busy, Keeper workspace requests now wait on
  their original SSH connection. The worker reassigns returned capacity and
  drops disconnected requests. Sandboxes shows waiting connections and their
  limit separately from running VMs and compute jobs. Update the worker
  service to enable this behavior.
