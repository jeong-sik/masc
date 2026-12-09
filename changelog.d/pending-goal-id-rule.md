### Internal

- The Goal id rule moves to the `goal_id_rule` library, and `Goal_store` re-exports it under the same names and constructors, so a library below Goal can check goal ids without depending on the Goal library (#PR).
