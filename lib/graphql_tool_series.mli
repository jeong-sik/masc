(** GraphQL projections over the retained tool-call ledger. *)
module Schema = Gql_field_error.Schema

val width_arg : Tool_metrics_series.width option Schema.Arg.arg_typ

type 'ctx types = {
  stat : ('ctx, Tool_metrics_series.stat option) Schema.typ;
  series : ('ctx, Tool_metrics_series.t option) Schema.typ;
}

val make : unit -> 'ctx types
(** Construct once per schema. Reuse [stat] for attributed sandbox calls,
    whole-window totals and ranked tools. The same field definitions project
    each bucket's summary with its own start time. *)
