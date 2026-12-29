### Upgrade notes

- Existing Mac shared-folder registrations remain readable. A restart or remount can disconnect registrations that use a device number.
- Before upgrading a registration or rolling it back, open the dashboard's Shared Storage settings while the original registration is still present. Record only currently effective grants and their access levels. Skip any grant marked with an identity or worker warning. Confirm that each Keeper is the same identity and that each Lane has the same installation and worker revision. Recheck immediately before restoring access, including when passing Keeper grants to `masc storage set`. Leave any grant out if the original grantee or its current eligibility cannot be verified.
- To migrate to UUID registration, re-register the same folder with `masc storage set` and the verified Keeper grants. This replaces the registration and clears Lane grants. Restore the verified Lane grants in Shared Storage settings, then check access before resuming Lane jobs. Keep the existing registration if you cannot safely inspect or restore its grants.
- To roll back to a version that cannot read UUID registrations, apply the same checks before removing those registrations. Re-register with the older version and restore only the grants that still meet those checks.

### Fixed

- A Mac shared folder registered with its volume UUID can reconnect after a restart or remount. Volumes that do not supply a UUID still use the device number at registration. A UUID registration requires the same UUID and directory inode on use. A filesystem clone that preserves both identifiers can also match.
