(** Links into the dashboard.

    The dashboard routes by the fragment, and its router
    (dashboard/src/routes/paths.ts) decides what a route opens. Every link
    another program hands out is made here. test/fixtures/dashboard-links.json
    holds one route of each screen; the tests on both sides read it. *)

type inbox_list =
  | Questions
  | Addon_questions
  | Tool_approvals
  | Channel_gate
  | Goal_confirmations

type screen =
  | Account
  | Account_slack
  | Models
  | Patchbay
  | Addon of string  (** An installation id. *)
  | Inbox
  | Inbox_item of inbox_list * string
  | Keeper_question of { keeper : string; ask_id : string }
      (** The Keeper identifies the journal that issued the Ask ID. *)
  | Artifact of { id : string; revision : int option }
  | Keeper of string
  | Keeper_connections of string
  | Keeper_service of { keeper : string; provider_id : string }
      (** The connections of the Keeper, with this service in focus. *)
  | Keeper_gift_windows of string
  | Keeper_postcard of { keeper : string; memory_id : string }

val route : screen -> string
(** ["/keepers/luna/config?section=connections"]. A name stays one segment
    whatever characters it holds. *)

val fragment : screen -> string
(** ["#"] and {!route}: a link from inside the dashboard. *)

val path : screen -> string
(** {!root} and {!fragment}: what follows the server's base URL. *)

val root : string
(** ["/dashboard"], where both servers answer with the dashboard. *)

val under_root : string
(** ["/dashboard/"], the prefix of every other path of the dashboard. *)

val assets_prefix : string
(** ["/dashboard/assets/"]. *)
