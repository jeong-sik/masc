(* The policy of a page decides what a browser may run
   and apply on the origin where a person signs in. *)

(** The frame of a page the account server writes itself: the document around
    a body, the line that names the place, its one style sheet, and the
    directive that lets a browser apply that sheet.

    The document is in Korean. A part in another language says so with a
    [lang] attribute of its own.

    The sheet is in the document, under a nonce ({!Csp_nonce}). A page that
    uses this frame writes no [style] attribute: a nonce covers a [<style>]
    element and never an attribute, so the policy would drop it. *)

(** [/dashboard#account], the account workspace of the dashboard: the address
    the CLI prints, and where {!console_path} redirects. *)
val dashboard_account_path : string

(** [/accounts/console], the address a sign-in returns to when it was asked
    for {!dashboard_account_path}. A return address with a fragment is
    refused ({!Oidc_login_transaction.Local_path}), so the sign-in returns
    here and the account server redirects it to {!dashboard_account_path}. *)
val console_path : string

(** [style-src 'nonce-<value>']: the directive a policy needs so that a
    browser applies the sheet {!document} wrote with the same [nonce]. With
    [default-src 'none'] and without this directive the browser applies no
    style at all. *)
val style_source : nonce:Csp_nonce.t -> string

(** [base-uri 'none'; form-action 'none'; frame-ancestors 'none']: the three
    limits [default-src] does not set, for a page that submits no form. Under
    them a browser takes no other base for the addresses of the page, sends
    no form from it, and shows it in no frame. *)
val formless_limits : string

(** [document ~nonce ~title body]: an HTML document whose head holds [title]
    and the sheet, and whose body is the line that names the place and then
    [body]. [title] and [body] are written as
    they are given, so they hold no request data. [nonce] is the nonce of
    the answer, on the [<style>] element. *)
val document : nonce:Csp_nonce.t -> title:string -> string -> string
