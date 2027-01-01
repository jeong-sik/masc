(** Gemini's token counts, and what they add up to.

    Gemini counts thoughts outside [candidatesTokenCount] and bills them at the
    output rate. It counts what a built-in tool put into the prompt outside
    [promptTokenCount] and bills it at the input rate. {!billed} adds both in,
    so the totals mean what they mean for OpenAI and Anthropic. *)

type t =
  { prompt : int  (** [promptTokenCount] *)
  ; candidates : int  (** [candidatesTokenCount] *)
  ; cached : int  (** [cachedContentTokenCount] *)
  ; thoughts : int option  (** [thoughtsTokenCount] *)
  ; tool_prompt : int option  (** [toolUsePromptTokenCount] *)
  }

val none : t

(** Return [None] if either inclusive count cannot be represented.
    A partial reading still belongs in the independent token observations. *)
val billed : t -> Types.api_usage option

(** [(expected, reported)] when Gemini's own [totalTokenCount] is not the sum
    {!billed} makes. That thoughts are counted apart is a convention, not a
    documented guarantee, so a disagreement is handed on as a value. It never
    changes the usage and never fails the response. Unrepresentable sums
    cannot establish a mismatch. *)
val total_mismatch : t -> reported:int option -> (int * int) option
