/**
 * @generated SignedSource<<c61ec98032a20a1f3041385be5721ab9>>
 * @relayHash 8ba9947e4a00ca115809a7c3f05709d6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b5f51e88399e9a7bbd773763ee4232f5663e93b7fdf8445632b45f160c997ea1

import { ConcreteRequest } from 'relay-runtime';
export type ModelJobLack = "ABLE_ACCOUNT" | "MODEL" | "OUTPUT_LIMIT" | "TABLE" | "%future added value";
export type PresetDefaultPromptsStatus = "DIFFERS" | "MATCHES" | "UNKNOWN" | "%future added value";
export type PresetSavedSettingsStatus = "DIFFERS" | "MATCHES" | "UNAVAILABLE" | "%future added value";
export type PresetDetailQuery$variables = {
  name: string;
};
export type PresetDetailQuery$data = {
  readonly preset: {
    readonly __typename: "PresetDetailFound";
    readonly defaultPrompts: {
      readonly changes: ReadonlyArray<{
        readonly currentSha256: string | null | undefined;
        readonly key: string;
        readonly savedSha256: string | null | undefined;
      }>;
      readonly status: PresetDefaultPromptsStatus;
    };
    readonly directory: string;
    readonly jobsBackToDefault: ReadonlyArray<{
      readonly job: string;
      readonly lacks: ModelJobLack | null | undefined;
      readonly onAfter: boolean;
      readonly onNow: boolean;
    }> | null | undefined;
    readonly preset: {
      readonly assignments: ReadonlyArray<{
        readonly keeper: string;
        readonly runtime: string;
      }>;
      readonly createdAt: string;
      readonly description: string;
      readonly instructions: ReadonlyArray<{
        readonly bytes: number;
        readonly keeperFile: string;
        readonly text: string | null | undefined;
      }>;
      readonly lanes: ReadonlyArray<{
        readonly enabled: boolean;
        readonly laneId: string;
        readonly maxOutputTokens: number | null | undefined;
        readonly steps: ReadonlyArray<{
          readonly effort: string | null | undefined;
          readonly model: string;
          readonly ownAccounts: ReadonlyArray<string> | null | undefined;
          readonly request: ReadonlyArray<{
            readonly key: string;
            readonly valueJson: string;
          }>;
          readonly service: string;
          readonly thinking: boolean | null | undefined;
        }> | null | undefined;
      }>;
      readonly name: string;
      readonly promptOverrides: ReadonlyArray<{
        readonly bytes: number;
        readonly key: string;
        readonly templateVariables: ReadonlyArray<string>;
        readonly value: string;
      }>;
    };
    readonly savedSettings: {
      readonly reason: string | null | undefined;
      readonly status: PresetSavedSettingsStatus;
    };
  } | {
    readonly __typename: "PresetDetailNotFound";
    readonly name: string;
  } | {
    readonly __typename: "PresetDetailUnavailable";
    readonly name: string;
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PresetDetailQuery = {
  response: PresetDetailQuery$data;
  variables: PresetDetailQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "name"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "name",
        "variableName": "name"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "preset",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "directory",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PresetSnapshot",
            "kind": "LinkedField",
            "name": "preset",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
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
                "name": "createdAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetPromptOverride",
                "kind": "LinkedField",
                "name": "promptOverrides",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "value",
                    "storageKey": null
                  },
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "templateVariables",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetInstruction",
                "kind": "LinkedField",
                "name": "instructions",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "keeperFile",
                    "storageKey": null
                  },
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "text",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetAssignment",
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
                    "name": "runtime",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetLane",
                "kind": "LinkedField",
                "name": "lanes",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "laneId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "enabled",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PresetStep",
                    "kind": "LinkedField",
                    "name": "steps",
                    "plural": true,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "service",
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
                        "name": "effort",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "thinking",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "ownAccounts",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "ModelRequestValue",
                        "kind": "LinkedField",
                        "name": "request",
                        "plural": true,
                        "selections": [
                          (v2/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "valueJson",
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
                    "name": "maxOutputTokens",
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
            "concreteType": "PresetSavedSettings",
            "kind": "LinkedField",
            "name": "savedSettings",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PresetJobBackToDefault",
            "kind": "LinkedField",
            "name": "jobsBackToDefault",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "job",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "onNow",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "onAfter",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lacks",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PresetDefaultPrompts",
            "kind": "LinkedField",
            "name": "defaultPrompts",
            "plural": false,
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetDefaultPromptChange",
                "kind": "LinkedField",
                "name": "changes",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "savedSha256",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "currentSha256",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PresetDetailFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "PresetDetailNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/),
          (v5/*:: as any*/)
        ],
        "type": "PresetDetailUnavailable",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PresetDetailQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PresetDetailQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "8ba9947e4a00ca115809a7c3f05709d6",
    "id": "b5f51e88399e9a7bbd773763ee4232f5663e93b7fdf8445632b45f160c997ea1",
    "metadata": {},
    "name": "PresetDetailQuery",
    "operationKind": "query",
    "text": "query PresetDetailQuery(\n  $name: String!\n) {\n  preset(name: $name) {\n    __typename\n    ... on PresetDetailFound {\n      directory\n      preset {\n        name\n        description\n        createdAt\n        promptOverrides {\n          key\n          value\n          bytes\n          templateVariables\n        }\n        instructions {\n          keeperFile\n          bytes\n          text\n        }\n        assignments {\n          keeper\n          runtime\n        }\n        lanes {\n          laneId\n          enabled\n          steps {\n            service\n            model\n            effort\n            thinking\n            ownAccounts\n            request {\n              key\n              valueJson\n            }\n          }\n          maxOutputTokens\n        }\n      }\n      savedSettings {\n        status\n        reason\n      }\n      jobsBackToDefault {\n        job\n        onNow\n        onAfter\n        lacks\n      }\n      defaultPrompts {\n        status\n        changes {\n          key\n          savedSha256\n          currentSha256\n        }\n      }\n    }\n    ... on PresetDetailNotFound {\n      name\n    }\n    ... on PresetDetailUnavailable {\n      name\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f2f36385fd309ce3ed6be55a52f21c80";

export default node;
