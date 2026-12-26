(** What a Keeper reads of the Board outside a tool call.

    One process keeps the Board. A Keeper that runs in a process of its own
    installs reads that ask that process; opening the store a second time would
    load every post again and take the lock its writer needs. *)

type t =
  { own_recent_posts : Keeper_meta_contract.keeper_meta -> Board.post list
        (** The Keeper's own posts, newest first, as many as
            [own_board_posts_max] says. *)
  ; post : post_id:string -> (Board.post, Board.board_read_error) result
  ; post_for_evidence : post_id:string -> (Board.post, Board.board_read_error) result
  ; comments : post_id:string -> (Board.comment list, Board.board_read_error) result
  ; posts_after : float * string option -> Board.post list
  ; newest_post : unit -> float * string option
  ; sources_readable : unit -> (unit, Board.board_read_error) result
  }

val of_store : t
(** Reads this process's own Board. *)

val current : unit -> t
(** {!of_store} until {!install}. *)

val install : t -> unit
