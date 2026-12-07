---
description: 런타임 연결 점검에서 모델에게 도구를 부르고 받은 값을 그대로 돌려 달라고 하는 질의
category: probe
operator_surface: primary
template_variables: []
---

Verify this exact model connection. Call runtime_readiness_challenge with no arguments. Read its result, then reply with only the JSON object {"challenge":"the exact challenge returned by the tool"}. Do not invent a challenge or use other tools.
