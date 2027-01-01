# Invitations on the account server

A multi-account installation runs the account server. A person joins it
through an invitation link, or because an Admin registered their identity
on the allowlist. This guide covers the routes with which an Admin issues,
lists and revokes invitations, how a Member joins with less than the whole
role, and what the routes do not do yet.

The host operator makes the first Admin invitation without a server, with
`masc auth bootstrap` and `masc auth invite`. Those commands write Admin
invitations only and revoke none. The steps are in
[Setting up the account server](account-server-setup.md).

## What the routes do

| Request | Answer |
| --- | --- |
| `POST /api/v1/auth/invites` with `{"role":"member"}`, `{"role":"admin"}`, `{"role":"player"}` or `{"role":"member","permission_set_id":"…"}` | 200 with the invitation. |
| `GET /api/v1/auth/invites` | 200 with every invitation, and no token. |
| `DELETE /api/v1/auth/invites/<invite_id>` | 204 with no body. |

The dashboard adds a final `request_id` to the POST body. Its canonical
lowercase UUIDv7 is the public invitation ID, separate from the secret in
the link. A client can use the same ID and body to retry a lost response.
The writer accepts at most one invitation per ID. Reuse gets 409 even
after revocation. The list can confirm that the invitation exists, but it
does not disclose its token. An empty list immediately after a timeout
cannot rule out a delayed write. Never retry that attempt with a fresh ID.
Old clients can omit the field. Update the server before the dashboard,
since older servers refuse unknown fields.

An issued invitation is answered as

```json
{"invite_id":"…","role":"member","expires_at_ms":1700086400000,"link":"/accounts/invite#…"}
```

- `link` is a reference on the account server. Put the address the person
  reaches the server at in front of it. The server names no address of its
  own in the answer.
- The part of `link` after `#` is the token. It is in this answer and
  nowhere else: the server keeps a digest of it. A link that is lost cannot
  be read again. Revoke the invitation and issue another.
- The invitation stays open for 24 hours, until one person joins through
  it, or until it is revoked.
- It lets a person in only while the Admin who issued it still is an Admin.
  When that Admin is demoted, disabled or deleted, their open links stop
  working, and they do not work again when that person is an Admin again. An
  allowlist entry stays: it names one identity, and the other Admins see it
  and can remove it.
- Whoever opens the link and signs in joins with the role of the
  invitation. An `admin` invitation makes an Admin, and a `player` invitation
  makes a Player, who plays the machines and does nothing else.

The list is `{"invites":[…]}`, one object per invitation, revoked and used
ones included: `invite_id`, `role`, `permission_set` (`null`, or
`{"permission_set_id":…,"name":…}` with a `name` that is `null` when the set
was deleted since), `issuer` (`{"kind":"local_operator"}` or
`{"kind":"admin","user_id":…}`), `expires_at_ms`, `status` and, for one a
person joined through, that person's `user_id`. `status` is `open`,
`expired`, `revocation_pending` (a revocation the log did not record: no one
joins through it, and revoking it again closes it), `issuer_ended` (the
Admin who issued it was demoted, disabled or deleted since: no one joins
through it), `revoked` or `consumed`.

## A Member who joins with less than the whole role

A permission set names what a Member may still do: some of the permissions of
the role, and the runtimes and effects they may use. It takes away the rest
and gives nothing that the role does not have. An Admin makes one at Account →
Permission Sets (`/dashboard#/account/permission-sets`).

A person who joins through a plain Member invitation has the whole role from
their first request, until an Admin attaches a set to them. An invitation that
names a set leaves no such gap: the person holds the set from the moment they
join.

- `{"role":"member","permission_set_id":"…"}` issues it. Only a Member is
  narrowed, so a set beside `admin` or `player` is a 400.
- An allowlist entry takes a set too, as the last member of its body:
  `POST /api/v1/auth/allowlist` with
  `{"provider":"github","user_id":…,"permission_set_id":"…"}`. Its list,
  `GET /api/v1/auth/allowlist`, has the same `permission_set` member.
- A person whose identity is on the allowlist and who comes with an invitation
  joins as the invitation says. A set that only the entry names is not
  attached.
- A set stays as long as somebody can still join with it. `DELETE
  /api/v1/auth/permission-sets/<id>` answers 409 and names the open
  invitations and entries: revoke or remove them first. An invitation that
  expired does not hold the set. `GET /api/v1/auth/permission-sets` counts them
  as `open_invitations` and `open_registrations`.
- After the person joined, `POST /api/v1/auth/members/<user_id>/permission-set`
  puts another set in the place of theirs in one step, and `DELETE` on the same
  path gives them the whole role.

## Who may call them

A browser session of an Admin. The request carries the session cookie and
comes from the origin of the account server. An issue and a revoke also
have the CSRF token of the session in the `x-masc-csrf-token` header;
`GET /auth/session` answers that token as `csrf_token`. The list needs no
CSRF token. A personal access token does not issue, list or revoke
invitations.

| Status | When |
| --- | --- |
| 400 | The body is not one of the four above, a permission set stands beside `admin` or `player`, or an id is not an id. |
| 401 | No session. |
| 403 | No CSRF token on an issue or a revoke, another origin, or a person who is not an Admin. |
| 404 | No invitation has the id, or no permission set has the `permission_set_id`. |
| 409 | The invitation was revoked before, or a person joined through it. |
| 503 | The authorization log cannot be written now. |

An invitation that expired and that no one used is still open in the log,
and is revoked as any other.

## From the page of an Admin

Account → Invites of the dashboard (`/dashboard#/account/invites`) makes,
lists and revokes invitations, with a permission set for a Member when one is
chosen. Account → Allowlist (`/dashboard#/account/allowlist`) has the same
choice. While the server has neither GitHub nor Google sign-in nobody can join,
so both pages say that in place of their form. A script, or the browser's
developer console on that page, calls the routes from an Admin's session as
follows:

```js
const { csrf_token } = await (await fetch("/auth/session")).json();
const issued = await (await fetch("/api/v1/auth/invites", {
  method: "POST",
  headers: { "content-type": "application/json", "x-masc-csrf-token": csrf_token },
  body: JSON.stringify({ role: "member" }),
})).json();
new URL(issued.link, location.origin).href; // the link to hand over
```

To list them:

```js
const { invites } = await (await fetch("/api/v1/auth/invites")).json();
```

To revoke it:

```js
await fetch("/api/v1/auth/invites/" + issued.invite_id, {
  method: "DELETE",
  headers: { "x-masc-csrf-token": csrf_token },
});
```

## What is not there yet

- An invitation has no other lifetime than 24 hours.
- The dashboard has no button for a Player invitation. An Admin issues one with
  `POST /api/v1/auth/invites` and `{"role":"player"}`.
