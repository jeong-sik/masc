(** The one place where a page with scripts runs inside the dashboard.

    [GET /dashboard/page-frame] answers a fixed document that names no origin
    and holds no user data. It hands the window that opened it a one-use port,
    takes a page through that port, and shows it in a second frame that names
    no origin either. The page cannot reach the dashboard, its cookies or its
    API. The policy here is inherited by the page, so it cannot reach another
    address or move there.

    Firefox and Safari have no way yet to refuse a WebRTC connection that the
    page opens by itself (RFC-published-pages-that-move, section 3). *)

(** [/dashboard/page-frame], the only address the dashboard page may frame. *)
val path : string

val respond : Httpun.Reqd.t -> unit
