### Upgrade notes

- Existing Mac shared-folder registrations remain readable. A restart or remount can disconnect registrations that use a device number. To migrate one, first record the folder's Keeper grants and Lane grants (installation and access level) in the dashboard's Shared Storage settings. Re-register the same folder with `masc storage set` and its Keeper grants, then restore each Lane grant in Shared Storage settings and verify access before resuming Lane jobs. `masc storage set` replaces the registration and clears Lane grants. If you cannot inspect or restore those grants, keep the existing registration. To go back to a version that cannot read UUID registrations, record the grants before removing those registrations and restore them after re-registering with that version.

### Fixed

- A Mac shared folder registered with its volume UUID can reconnect after a restart or remount. Volumes that do not supply a UUID still use the device number at registration. A UUID registration requires the same UUID and directory inode on use. A filesystem clone that preserves both identifiers can also match.
