(** Runtime adapter installed by the workspace engine. The only model
    request available to an effect-bearing branch is the same isolated
    request used for private work. *)
type panel =
  { invitation : keeper:string -> event:string -> (Keeper_fork.input option, string) result
  ; capture : Keeper_fork_store.row -> Keeper_fork_runner.capture
  ; prepare :
      Keeper_fork_store.row ->
      compute:(running:Keeper_fork_store.row -> authorize:(unit -> (unit, Keeper_fork_runner.failure) result) -> (Keeper_fork.draft, Keeper_fork_runner.failure) result) -> Keeper_fork_runner.preflight
  ; observe : Keeper_fork_store.row -> string option
  }

type channel =
  { reply :
      Keeper_fork_store.row -> Keeper_fork_dialogue.t -> Keeper_fork.draft ->
      (Keeper_fork.draft * (Keeper_fork_store.row -> Keeper_fork_runner.effect_result), string) result
      (** Turns the model's decision into the exact text to send and one
          send of it. An error sends nothing, and the message goes back to
          the Keeper's own turn. The send runs after its durable intent and
          checks the Keeper and the channel again first. *)
  ; settled : Keeper_fork_store.row -> unit
      (** After the transcript holds the result. A restart can repeat it. *)
  }

val publish : instance:string -> keeper:string -> unit
(** Tell this instance's operator observers that the Keeper's fork view
    changed. The event carries only the Keeper's name. *)

val start :
  sw:Eio.Switch.t -> base_path:string -> instance:(unit -> string option) -> panel:panel ->
  channel:channel -> (Keeper_fork_runner.t, string) result
(** Call on the server's root switch under its exclusive BasePath lease,
    before allowing admissions. The engine periodically pulses this
    supervisor to retry unconfirmed deliveries and read back destinations. *)

module For_testing : sig
  val start :
    walk:(base_path:string -> recheck:(unit -> (unit, Keeper_fork_runner.failure) result) ->
          Keeper_fork.input -> (Keeper_fork.draft, Keeper_fork_runner.failure) result) ->
    sw:Eio.Switch.t -> base_path:string -> instance:(unit -> string option) -> panel:panel ->
    channel:channel -> (Keeper_fork_runner.t, string) result
  (** [start] with [walk] in place of the model request. Every check before
      and after the request still runs; [walk] must call [recheck] first. *)
end

val deliver :
  base_path:string -> Keeper_fork_store.row -> receipt:string -> (string, string) result
(** Durable handoff under the original owner's shutdown fence.
    A successful return names the exact receipt durably accepted by the
    parent queue or the original channel transcript. A transcript handoff
    does not enqueue another turn. A channel fork that sent nothing gives its
    original message to the Keeper's chat queue instead, under the key that
    the message would have had without a fork. Neither proves a completed
    parent turn. *)
