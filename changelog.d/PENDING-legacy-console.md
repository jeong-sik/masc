### Removed

- Dashboard: the old account console bundle (`dashboard/src/accounts`, its
  second Vite build and `assets/dashboard/accounts`) is gone; Runtime →
  Quotas keeps the key and check readers it used. The account server no
  longer answers `/accounts/console/assets/<path>` or
  `/accounts/console/base.css`. `/accounts/console` still redirects to
  `/dashboard#account`, and the account guides and CLI help now name
  Account → Invites, Allowlist, Members and Tokens.
