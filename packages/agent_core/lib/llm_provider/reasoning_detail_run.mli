(** Joining the reasoning details a provider streams one per token.

    An OpenAI-compatible stream sends a [reasoning.text] detail per token: one
    object carrying a few characters of text and the same type, format and
    index as its neighbours. Kept one per token, a block's details are about
    twelve times its text (one live checkpoint: 772,693 details for 3,048
    blocks, 64 MB beside 5.4 MB of reasoning_content). *)

(** [join details] makes one detail of each run of neighbours that differ only
    in their text. A detail with any other field (signature, id, data) is kept
    as it arrived, and one with another type, format or index starts a new
    run. *)
val join : Types.reasoning_detail list -> Types.reasoning_detail list
