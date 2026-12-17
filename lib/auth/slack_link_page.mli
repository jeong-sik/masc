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
  ; redeem : string
  ; team_member : string
  ; link_id_member : string
  ; code_member : string
  }

(** ["/auth/slack/link"], where {!Slack_link_routes} serves {!page}. *)
val page_path : string

(** The page at {!page_path}. Its script reads the session; with none it
    sends the browser to the sign-in at [/] with a return path back here.
    With one it lists the person's links from [routes.links], with a button
    that unlinks each, and a button that starts a link when the list says the
    server can. A [team] query parameter is sent with the start.

    A [code] query parameter is a one-time code that a Keeper app gave the
    Slack account it turned away. The script sends it to [routes.code] and
    shows the account it names, with the warning that this account will act
    as the person, and a button that sends it to [routes.redeem]. Opening
    the page spends no code; only the button does. *)
val page : routes -> nonce:Csp_nonce.t -> Login_routes.answer

(** The 200 page of a linked account. It moves the browser to the screen the
    link started from, with a same-site navigation, which carries the
    [SameSite=Strict] session cookie that Slack's redirect did not. Each
    screen is a constant path of this module: {!page_path}, or the Slack tab
    of the dashboard ([/dashboard#/account/slack]). The choice is closed, so
    no caller can hand this page a place to go. *)
val linked : return_to:Oidc_login_transaction.Slack_link.return_to -> Login_routes.answer

(** A refused callback: the status and the sentence of the failure, and a
    link back to [back], mapped as {!linked} maps its screen. *)
val refused
  :  back:Oidc_login_transaction.Slack_link.return_to
  -> Slack_link_failure.t
  -> Login_routes.answer
