; Keeper knowledge evaluation (RFC a-keeper-keeps-knowledge-until-its-source-ends
; §5). The contract, verdict rule and score are a library so the operator's
; command and the suite link the same code.

(library
 (name keeper_knowledge_lib)
 (wrapped false)
 (modules
  keeper_knowledge_json
  keeper_knowledge_contract
  keeper_knowledge_case
  keeper_knowledge_evidence
  keeper_knowledge_score)
 (libraries yojson digestif masc_time_codec))

(executable
 (name keeper_knowledge_eval)
 (modules
  keeper_knowledge_eval
  keeper_knowledge_judge
  keeper_knowledge_export
  keeper_knowledge_units
  keeper_knowledge_received)
 (libraries masc_test_deps masc keeper_knowledge_lib))
