/**
 * @generated SignedSource<<5dd23c5b841fa106354c092550fdba63>>
 * @relayHash d82d826e4bad3e062f5d01e1636ad67e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b37462348298f10329e1e506b9310d4da7ccdcf10e7eb3256e15bc01e006cac1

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
  "name": "defaultRoute",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "spareLane",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "modelIdentity",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "cause",
  "storageKey": null
},
v5 = [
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
    "concreteType": "RuntimeReviewModel",
    "kind": "LinkedField",
    "name": "reviewModel",
    "plural": false,
    "selections": [
      (v3/*:: as any*/),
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
      (v4/*:: as any*/),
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
      (v4/*:: as any*/),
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
v6 = [
  {
    "kind": "InlineDataFragmentSpread",
    "name": "RuntimeResolvedRuntime_runtime",
    "selections": (v5/*:: as any*/),
    "args": null,
    "argumentDefinitions": ([]/*:: as any*/)
  }
],
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "laneId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runtimeIds",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "RuntimeResolvedLane",
  "kind": "LinkedField",
  "name": "lanes",
  "plural": true,
  "selections": [
    (v7/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "declared",
      "storageKey": null
    },
    (v8/*:: as any*/),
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
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "exactLanes",
  "plural": false,
  "selections": [
    (v10/*:: as any*/),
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
            (v7/*:: as any*/),
            (v8/*:: as any*/)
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
v12 = {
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
        (v10/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v7/*:: as any*/)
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
v13 = {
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
v14 = {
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
        (v3/*:: as any*/),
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
          (v9/*:: as any*/),
          (v11/*:: as any*/),
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          (v14/*:: as any*/)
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
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "defaultRuntime",
            "plural": false,
            "selections": (v5/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "RuntimeResolvedRuntime",
            "kind": "LinkedField",
            "name": "runtimes",
            "plural": true,
            "selections": (v5/*:: as any*/),
            "storageKey": null
          },
          (v9/*:: as any*/),
          (v11/*:: as any*/),
          (v12/*:: as any*/),
          (v13/*:: as any*/),
          (v14/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "d82d826e4bad3e062f5d01e1636ad67e",
    "id": "b37462348298f10329e1e506b9310d4da7ccdcf10e7eb3256e15bc01e006cac1",
    "metadata": {},
    "name": "RuntimeResolvedQuery",
    "operationKind": "query",
    "text": "query RuntimeResolvedQuery {\n  runtimeResolved {\n    generatedAt\n    defaultRoute\n    spareLane\n    defaultRuntime {\n      ...RuntimeResolvedRuntime_runtime\n    }\n    runtimes {\n      ...RuntimeResolvedRuntime_runtime\n    }\n    lanes {\n      laneId\n      declared\n      runtimeIds\n      order\n    }\n    exactLanes {\n      __typename\n      ... on RuntimeExactLanesRead {\n        lanes {\n          laneId\n          runtimeIds\n        }\n      }\n      ... on RuntimeExactLanesUnavailable {\n        reason\n      }\n    }\n    assignments {\n      keeper\n      assignmentSource\n      resolved {\n        __typename\n        ... on RuntimeAssignmentLane {\n          laneId\n        }\n        ... on RuntimeAssignmentMissing {\n          missing\n        }\n      }\n    }\n    media {\n      visionReader\n      imageGenerator\n    }\n    reviewModelCatalog {\n      families {\n        modelIdentity\n        variantModelIds\n      }\n      unspecifiedModels\n    }\n  }\n}\n\nfragment RuntimeResolvedRuntime_runtime on RuntimeResolvedRuntime {\n  runtimeId\n  provider\n  providerId\n  model\n  declaredReasoningEffort\n  exactSlotKind\n  effectiveMaxContext\n  maxContextSource\n  maxOutputTokens\n  isLocal\n  credentialState\n  reviewModel {\n    modelIdentity\n    displayLabel\n    status\n  }\n  supportsImageInput\n  supportsImageOutput\n  lastAnsweredAt\n  quotaRest {\n    cause\n    resetStated\n    until\n  }\n  failedAttempt {\n    notedAt\n    failure\n    recordedBy\n  }\n  standing {\n    state\n    cause\n    until {\n      at\n      by\n    }\n  }\n  accountFactNotedAt\n  admission {\n    scope\n    declaredMax\n    enforcedForRuntime\n    slots {\n      maxSlots\n      active\n      available\n      queueLength\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "65a8b449aea088941c09e9f2b0a8ccdc";

export default node;
