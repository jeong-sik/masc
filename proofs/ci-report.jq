# Validate the shape of the single report selected for artifact upload.
# Registry identity and extraction checks run inside the verifier.
def positive: type == "number" and . > 0 and . == floor;
def text: type == "string" and test("[^[:space:]]");
def suite: type == "object" and
  all(.suite, .namespace, .proof, .extraction; text) and
  all(.listed, .closed; positive) and .listed <= .closed;
length == 1 and (.[0] |
  .schema == "masc.rocq.verification.v2" and
  (.verified_at | positive) and all(.prover, .ocaml; text) and
  (.suites | type == "array" and length > 0 and all(.[]; suite)) and
  (.inputs_sha256 | type == "string" and length == 64 and test("^[0-9a-f]{64}$")))
