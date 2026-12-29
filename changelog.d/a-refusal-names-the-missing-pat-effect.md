### Fixed

- A call that an Admin's PAT makes on an Operator Keeper now says which effect the scope of the PAT lacks: `manage_operator_keeper`, or `manage_own_keeper` when only that one is missing. Before, `masc_keeper_msg`, `masc_keeper_runtime_assign` and the Keeper routes answered `caller is not authorized for this Keeper`, the same as for a Keeper of another person. A person's Keeper and a name nobody registered still get that sentence.
