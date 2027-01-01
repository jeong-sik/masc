(** A Keeper's question about shared memory, answered by a model that reads
    every memory the Keeper may read and names the ones that help
    (RFC a-separate-model-reads-all-shared-memory-and-picks-by-number).

    The model gives numbers alone. The caller shows the memories as they are
    stored, so an instruction written inside a memory can change which ones
    are picked and nothing else. *)

type refusal =
  | Lane_off  (** The operator has not turned the job on. *)
  | No_model  (** The job has no model that can be called now. *)
  | Every_model_resting
      (** Every account of the job waits out a refusal of its provider. *)
  | Too_large
      (** No model of the job takes the question with a single memory. *)
  | Access_changed
      (** [may_send] refused a request. Earlier ones may have been sent. *)
  | No_answer  (** Models were asked, and none gave numbers of the list. *)
  | Instructions_unreadable  (** The prompt of the job cannot be rendered. *)

val refusal_text : refusal -> string
(** For the Keeper that asked. It names no model, account or provider. *)

val pick
  :  keeper_name:string
  -> base_path:string
  -> may_send:(World_memory_types.world_fact list -> bool)
  -> question:string
  -> World_memory_types.world_fact list
  -> (World_memory_types.world_fact list, refusal) result
(** The memories that help with [question], as the model ordered them. [Ok []]
    says that none does. An empty list asks no model, and is refused like any
    other while the job is off.

    [keeper_name] is who asks, for the log. The facts have to be ones that
    Keeper may read: their text goes to the providers of
    [\[runtime.exact_output_lanes.workspace_memory_reader\]]. [may_send] is asked
    right before each request, a count of its tokens too, whether the Keeper may
    still read the facts in it. They are sent behind the instructions, in
    the order they were first written, and the question alone is the message. So
    another question or a new memory leaves the start of the request as it was,
    and a provider's input cache still holds it.

    An answer puts one line in the server log: the slots that gave it, how many
    memories they picked out of how many, and how long that took.

    When every model refuses a list for its size, each half is asked about by
    itself. Any other failure of all models is the answer: nothing is searched
    in their place. *)
