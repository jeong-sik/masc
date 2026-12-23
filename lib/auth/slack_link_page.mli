(* The HTML that the Slack link routes answer: the page where a person sees,
   adds and removes their Slack links, and the two pages of the callback. *)

(** The pages of {!Slack_link_routes}. None of them holds request data in a
    script: the page's script reads the query and the session itself, and
    the page after a link reads its next path from a link of the page. Each
    page draws the nonce of its script and sheet, and sends no Referer that
    would carry the code of the callback URL. *)

(** What the page's script calls: the paths of the routes and the JSON
    members of their bodies. {!Slack_link_routes} owns them. *)
type routes =
  { start : string
  ; unlink : string
  ; links : string
  ; code : string
  ; link_id_member : string
  ; code_member : string
  ; expires_at_ms_member : string
  }

(** ["/auth/slack/link"], where {!Slack_link_routes} serves {!page}. *)
val page_path : string

(** The page at {!page_path}. Its script reads the session; with none it
    sends the browser to the sign-in at [/] with a return path back here.
    With one it lists the person's links from [routes.links], with a button
    that unlinks each, and a button that starts a link when the list says the
    server can. A second button takes a one-time code from [routes.code] and shows it with the
    time it ends, to send a Keeper app by direct message from an account
    the start cannot reach. *)
val page : routes -> nonce:Csp_nonce.t -> Login_routes.answer

(** The 200 page of a linked account. It moves the browser to the screen the
    link started from, with a same-site navigation, which carries the
    [SameSite=Strict] session cookie that Slack's redirect did not. Each
    screen is a closed choice. A Keeper registration goes back to its
    connection settings and confirms ownership. The other screens report
    only a personal link. *)
val linked : return_to:Oidc_login_transaction.Slack_link.return_to -> Login_routes.answer

(** A refused callback keeps the failure status, tells the person which
    operation failed and links back to the screen selected by [back]. *)
val refused
  :  back:Oidc_login_transaction.Slack_link.return_to
  -> Slack_link_failure.t
  -> Login_routes.answer
