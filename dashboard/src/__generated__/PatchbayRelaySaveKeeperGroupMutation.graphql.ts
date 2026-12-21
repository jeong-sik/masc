/**
 * @generated SignedSource<<20fb64a74be38670efd0a9ca5c7ee020>>
 * @relayHash a50e9ce85ffd63943ca42a1f645270a5
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ef72339a14a9cae89a6f6d37dc44bdab18da8f57558d3bad9d11ef6ba80e88ed

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PatchbayGroupCheckInput = {
  argv: ReadonlyArray<string>;
  harnessSha256?: string | null | undefined;
  name: string;
  runner?: string | null | undefined;
  steps: ReadonlyArray<string>;
  timeoutSec?: number | null | undefined;
};
export type PatchbayRelaySaveKeeperGroupMutation$variables = {
  checks?: ReadonlyArray<PatchbayGroupCheckInput> | null | undefined;
  createOnly: boolean;
  description: string;
  goals: ReadonlyArray<string>;
  id: string;
  instructions: string;
  name: string;
  requiredIdentities?: ReadonlyArray<string> | null | undefined;
};
export type PatchbayRelaySaveKeeperGroupMutation$data = {
  readonly saveKeeperGroup: {
    readonly __typename: "KeeperGroupValidationFailure";
    readonly reason: string;
  } | {
    readonly __typename: "SaveKeeperGroupSuccess";
    readonly group: {
      readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayGroup_group">;
    };
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayRelaySaveKeeperGroupMutation = {
  response: PatchbayRelaySaveKeeperGroupMutation$data;
  variables: PatchbayRelaySaveKeeperGroupMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "checks"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "createOnly"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "description"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "goals"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "id"
},
v5 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "instructions"
},
v6 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "name"
},
v7 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "requiredIdentities"
},
v8 = [
  {
    "kind": "Variable",
    "name": "checks",
    "variableName": "checks"
  },
  {
    "kind": "Variable",
    "name": "createOnly",
    "variableName": "createOnly"
  },
  {
    "kind": "Variable",
    "name": "description",
    "variableName": "description"
  },
  {
    "kind": "Variable",
    "name": "goals",
    "variableName": "goals"
  },
  {
    "kind": "Variable",
    "name": "id",
    "variableName": "id"
  },
  {
    "kind": "Variable",
    "name": "instructions",
    "variableName": "instructions"
  },
  {
    "kind": "Variable",
    "name": "name",
    "variableName": "name"
  },
  {
    "kind": "Variable",
    "name": "requiredIdentities",
    "variableName": "requiredIdentities"
  }
],
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runner",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "timeoutSec",
  "storageKey": null
},
v14 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v15 = [
  (v10/*:: as any*/),
  (v11/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "description",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "instructions",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "goals",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "requiredIdentities",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayGroupMember",
    "kind": "LinkedField",
    "name": "members",
    "plural": true,
    "selections": [
      (v11/*:: as any*/),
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
    "concreteType": "PatchbayOutJack",
    "kind": "LinkedField",
    "name": "outJacks",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "jack",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "produced",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbayGroupCheck",
    "kind": "LinkedField",
    "name": "checks",
    "plural": true,
    "selections": [
      (v11/*:: as any*/),
      (v12/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "harnessSha256",
        "storageKey": null
      },
      (v13/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "argv",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "steps",
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "checkRuns",
    "plural": false,
    "selections": [
      (v9/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadableRows",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "endVerified",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCheckRun",
            "kind": "LinkedField",
            "name": "runs",
            "plural": true,
            "selections": [
              (v10/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "check",
                "storageKey": null
              },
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
                "name": "task",
                "storageKey": null
              },
              (v12/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "artifacts",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "startedAt",
                "storageKey": null
              },
              (v13/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "status",
                "plural": false,
                "selections": [
                  (v9/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "stopRequestedBy",
                        "storageKey": null
                      }
                    ],
                    "type": "PatchbayCheckRunRunning",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "endedAt",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "ending",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "failedSteps",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "progress",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "sentence",
                        "storageKey": null
                      }
                    ],
                    "type": "PatchbayCheckRunEnded",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PatchbayCheckRunsListing",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v14/*:: as any*/),
        "type": "PatchbayCheckRunsUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
],
v16 = {
  "kind": "InlineFragment",
  "selections": (v14/*:: as any*/),
  "type": "KeeperGroupValidationFailure",
  "abstractKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/),
      (v5/*:: as any*/),
      (v6/*:: as any*/),
      (v7/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelaySaveKeeperGroupMutation",
    "selections": [
      {
        "alias": null,
        "args": (v8/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "saveKeeperGroup",
        "plural": false,
        "selections": [
          (v9/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayGroup",
                "kind": "LinkedField",
                "name": "group",
                "plural": false,
                "selections": [
                  {
                    "kind": "InlineDataFragmentSpread",
                    "name": "PatchbayRelayGroup_group",
                    "selections": (v15/*:: as any*/),
                    "args": null,
                    "argumentDefinitions": []
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "SaveKeeperGroupSuccess",
            "abstractKey": null
          },
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v4/*:: as any*/),
      (v1/*:: as any*/),
      (v6/*:: as any*/),
      (v2/*:: as any*/),
      (v5/*:: as any*/),
      (v3/*:: as any*/),
      (v7/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayRelaySaveKeeperGroupMutation",
    "selections": [
      {
        "alias": null,
        "args": (v8/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "saveKeeperGroup",
        "plural": false,
        "selections": [
          (v9/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayGroup",
                "kind": "LinkedField",
                "name": "group",
                "plural": false,
                "selections": (v15/*:: as any*/),
                "storageKey": null
              }
            ],
            "type": "SaveKeeperGroupSuccess",
            "abstractKey": null
          },
          (v16/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "a50e9ce85ffd63943ca42a1f645270a5",
    "id": "ef72339a14a9cae89a6f6d37dc44bdab18da8f57558d3bad9d11ef6ba80e88ed",
    "metadata": {},
    "name": "PatchbayRelaySaveKeeperGroupMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelaySaveKeeperGroupMutation(\n  $id: String!\n  $createOnly: Boolean!\n  $name: String!\n  $description: String!\n  $instructions: String!\n  $goals: [String!]!\n  $requiredIdentities: [String!]\n  $checks: [PatchbayGroupCheckInput!]\n) {\n  saveKeeperGroup(id: $id, createOnly: $createOnly, name: $name, description: $description, instructions: $instructions, goals: $goals, requiredIdentities: $requiredIdentities, checks: $checks) {\n    __typename\n    ... on SaveKeeperGroupSuccess {\n      group {\n        ...PatchbayRelayGroup_group\n      }\n    }\n    ... on KeeperGroupValidationFailure {\n      reason\n    }\n  }\n}\n\nfragment PatchbayRelayGroup_group on PatchbayGroup {\n  id\n  name\n  description\n  instructions\n  goals\n  requiredIdentities\n  members {\n    name\n    status\n  }\n  outJacks {\n    jack\n    produced\n  }\n  checks {\n    name\n    runner\n    harnessSha256\n    timeoutSec\n    argv\n    steps\n  }\n  checkRuns {\n    __typename\n    ... on PatchbayCheckRunsListing {\n      unreadableRows\n      endVerified\n      runs {\n        id\n        check\n        keeper\n        task\n        runner\n        artifacts\n        startedAt\n        timeoutSec\n        status {\n          __typename\n          ... on PatchbayCheckRunRunning {\n            stopRequestedBy\n          }\n          ... on PatchbayCheckRunEnded {\n            endedAt\n            ending\n            failedSteps\n            progress\n            sentence\n          }\n        }\n      }\n    }\n    ... on PatchbayCheckRunsUnavailable {\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "ea290fa905dce91809ddbea385337ced";

export default node;
