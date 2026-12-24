/**
 * @generated SignedSource<<2f6f7e25466b8818d28b12f1d9ca8993>>
 * @relayHash b32584e77d8499345a8e868497027c7b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 60e56db1bc3fa7778759037f53aab1a842132bf31cf7f0767a129d5c03f61bf9

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type RuntimeAssignmentSource = "DEFAULT" | "EXPLICIT" | "%future added value";
export type RuntimeLaneOrder = "FIXED" | "SPREAD_BY_KEEPER" | "%future added value";
export type RuntimeResolvedQuery$variables = Record<PropertyKey, never>;
export type RuntimeResolvedQuery$data = {
  readonly runtimeResolved: {
    readonly assignments: ReadonlyArray<{
      readonly assignmentSource: RuntimeAssignmentSource;
      readonly keeper: string;
      readonly resolved: {
        readonly __typename: "RuntimeAssignmentLane";
        readonly laneId: string;
      } | {
        readonly __typename: "RuntimeAssignmentMissing";
        readonly missing: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
    readonly configPath: string | null | undefined;
    readonly defaultRoute: string | null | undefined;
    readonly defaultRuntime: {
      readonly " $fragmentSpreads": FragmentRefs<"RuntimeResolvedRuntime_runtime">;
    } | null | undefined;
    readonly exactLanes: {
      readonly __typename: "RuntimeExactLanesRead";
      readonly lanes: ReadonlyArray<{
        readonly laneId: string;
        readonly runtimeIds: ReadonlyArray<string>;
      }>;
    } | {
      readonly __typename: "RuntimeExactLanesUnavailable";
      readonly reason: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly generatedAt: string;
    readonly lanes: ReadonlyArray<{
      readonly declared: boolean;
      readonly laneId: string;
      readonly order: RuntimeLaneOrder;
      readonly runtimeIds: ReadonlyArray<string>;
    }>;
    readonly media: {
      readonly imageGenerator: string | null | undefined;
      readonly visionReader: string | null | undefined;
    };
    readonly reviewModelCatalog: {
      readonly families: ReadonlyArray<{
        readonly modelIdentity: string;
        readonly variantModelIds: ReadonlyArray<string>;
      }>;
      readonly unspecifiedModels: ReadonlyArray<string>;
    };
    readonly runtimes: ReadonlyArray<{
      readonly " $fragmentSpreads": FragmentRefs<"RuntimeResolvedRuntime_runtime">;
    }>;
    readonly spareLane: string | null | undefined;
  };
};
export type RuntimeResolvedQuery = {
  response: RuntimeResolvedQuery$data;
  variables: RuntimeResolvedQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "generatedAt",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "configPath",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "defaultRoute",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "spareLane",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "modelIdentity",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cause",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "runtimeId",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "provider",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "providerId",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "model",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "declaredReasoningEffort",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "exactSlotKind",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "exactBodyDeadlineMissing",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "effectiveMaxContext",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "maxContextSource",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "maxOutputTokens",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "isLocal",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "credentialState",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "credentialReady",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeReviewModel",
    "kind": "LinkedField",
    "name": "reviewModel",
    "plural": false,
    "selections": [
      (v4/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "displayLabel",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "effectiveEffort",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "isAntigravity",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "status",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "supportsImageInput",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "supportsImageOutput",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "lastAnsweredAt",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeQuotaRest",
    "kind": "LinkedField",
    "name": "quotaRest",
    "plural": false,
    "selections": [
      (v5/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "resetStated",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "until",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeFailedAttempt",
    "kind": "LinkedField",
    "name": "failedAttempt",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "notedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "failure",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "recordedBy",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeStanding",
    "kind": "LinkedField",
    "name": "standing",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "state",
        "storageKey": null
      },
      (v5/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeStandingUntil",
        "kind": "LinkedField",
        "name": "until",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "at",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "by",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "accountFactNotedAt",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeAdmission",
    "kind": "LinkedField",
    "name": "admission",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "scope",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "declaredMax",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "enforcedForRuntime",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeAdmissionSlots",
        "kind": "LinkedField",
        "name": "slots",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "maxSlots",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "active",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "available",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "queueLength",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
],
v7 = [
  {
    "kind": "InlineDataFragmentSpread",
    "name": "RuntimeResolvedRuntime_runtime",
    "selections": (v6/*:: as any*/),
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "laneId",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runtimeIds",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeResolvedLane",
  "kind": "LinkedField",
  "name": "lanes",
  "plural": true,
  "selections": [
    (v8/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "declared",
      "storageKey": null
    },
    (v9/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "order",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "exactLanes",
  "plural": false,
  "selections": [
    (v11/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "RuntimeExactLane",
          "kind": "LinkedField",
          "name": "lanes",
          "plural": true,
          "selections": [
            (v8/*:: as any*/),
            (v9/*:: as any*/)
          ],
          "storageKey": null
        }
      ],
      "type": "RuntimeExactLanesRead",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "reason",
          "storageKey": null
        }
      ],
      "type": "RuntimeExactLanesUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeKeeperAssignment",
  "kind": "LinkedField",
  "name": "assignments",
  "plural": true,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "keeper",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "assignmentSource",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "resolved",
      "plural": false,
      "selections": [
        (v11/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v8/*:: as any*/)
          ],
          "type": "RuntimeAssignmentLane",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "missing",
              "storageKey": null
            }
          ],
          "type": "RuntimeAssignmentMissing",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeMediaOverrides",
  "kind": "LinkedField",
  "name": "media",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "visionReader",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "imageGenerator",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeReviewModelCatalog",
  "kind": "LinkedField",
  "name": "reviewModelCatalog",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "RuntimeReviewModelFamily",
      "kind": "LinkedField",
      "name": "families",
      "plural": true,
      "selections": [
        (v4/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "variantModelIds",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unspecifiedModels",
      "storageKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "RuntimeResolvedQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeResolved",
        "kind": "LinkedField",
        "name": "runtimeResolved",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "defaultRuntime",
            "plural": false,
            "selections": (v7/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "runtimes",
            "plural": true,
            "selections": (v7/*:: as any*/),
            "storageKey": null
          },
          (v10/*:: as any*/),
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          (v14/*:: as any*/),
          (v15/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "RuntimeResolvedQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeResolved",
        "kind": "LinkedField",
        "name": "runtimeResolved",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "defaultRuntime",
            "plural": false,
            "selections": (v6/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "runtimes",
            "plural": true,
            "selections": (v6/*:: as any*/),
            "storageKey": null
          },
          (v10/*:: as any*/),
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          (v14/*:: as any*/),
          (v15/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "b32584e77d8499345a8e868497027c7b",
    "id": "60e56db1bc3fa7778759037f53aab1a842132bf31cf7f0767a129d5c03f61bf9",
    "metadata": {},
    "name": "RuntimeResolvedQuery",
    "operationKind": "query",
    "text": "query RuntimeResolvedQuery {\n  runtimeResolved {\n    generatedAt\n    configPath\n    defaultRoute\n    spareLane\n    defaultRuntime {\n      ...RuntimeResolvedRuntime_runtime\n    }\n    runtimes {\n      ...RuntimeResolvedRuntime_runtime\n    }\n    lanes {\n      laneId\n      declared\n      runtimeIds\n      order\n    }\n    exactLanes {\n      __typename\n      ... on RuntimeExactLanesRead {\n        lanes {\n          laneId\n          runtimeIds\n        }\n      }\n      ... on RuntimeExactLanesUnavailable {\n        reason\n      }\n    }\n    assignments {\n      keeper\n      assignmentSource\n      resolved {\n        __typename\n        ... on RuntimeAssignmentLane {\n          laneId\n        }\n        ... on RuntimeAssignmentMissing {\n          missing\n        }\n      }\n    }\n    media {\n      visionReader\n      imageGenerator\n    }\n    reviewModelCatalog {\n      families {\n        modelIdentity\n        variantModelIds\n      }\n      unspecifiedModels\n    }\n  }\n}\n\nfragment RuntimeResolvedRuntime_runtime on RuntimeResolvedRuntime {\n  runtimeId\n  provider\n  providerId\n  model\n  declaredReasoningEffort\n  exactSlotKind\n  exactBodyDeadlineMissing\n  effectiveMaxContext\n  maxContextSource\n  maxOutputTokens\n  isLocal\n  credentialState\n  credentialReady\n  reviewModel {\n    modelIdentity\n    displayLabel\n    effectiveEffort\n    isAntigravity\n    status\n  }\n  supportsImageInput\n  supportsImageOutput\n  lastAnsweredAt\n  quotaRest {\n    cause\n    resetStated\n    until\n  }\n  failedAttempt {\n    notedAt\n    failure\n    recordedBy\n  }\n  standing {\n    state\n    cause\n    until {\n      at\n      by\n    }\n  }\n  accountFactNotedAt\n  admission {\n    scope\n    declaredMax\n    enforcedForRuntime\n    slots {\n      maxSlots\n      active\n      available\n      queueLength\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "27215e30102e16d17f95b9c1860186ac";

export default node;
