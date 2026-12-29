(** The one place where a page with scripts runs inside the dashboard.

    [GET /dashboard/page-frame] answers a fixed document that names no origin
    and holds no user data. It hands the window that opened it a one-use port,
    takes a page through that port, and becomes that page. The page keeps the
    policy of this answer: it cannot reach the dashboard, its cookies or its
    API, nor another address.

    The page is not put in a second frame. Chromium ends the process of a page
    that only inherits Connection-Allowlist when it opens a WebRTC connection
    (156, 2026-12-29), and the dashboard can be in that process.

    What the page frames is refused here. Where the page itself moves is up to
    the document that frames it, so that document needs a [frame-src] that
    names only {!path}, as the dashboard page has.

    Firefox and Safari have no way yet to refuse a WebRTC connection that the
    page opens by itself (RFC-published-pages-that-move, section 3). *)

(** [/dashboard/page-frame], the only address the dashboard page may frame. *)
val path : string

val respond : Httpun.Reqd.t -> unit
