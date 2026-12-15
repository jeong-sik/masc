/**
 * @generated SignedSource<<c7a8596ec4791ca80399f5edd22875ce>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PresetDefaultPromptsStatus = "DIFFERS" | "MATCHES" | "UNKNOWN" | "%future added value";
export type PresetSavedSettingState = "CLEARED" | "UNRECORDED" | "VALUE" | "%future added value";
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
        readonly text: string;
      }>;
      readonly lanes: ReadonlyArray<{
        readonly available: boolean;
        readonly cliSlots: ReadonlyArray<string>;
        readonly enabled: boolean;
        readonly laneId: string;
        readonly maxOutputTokens: {
          readonly state: PresetSavedSettingState;
          readonly value: number | null | undefined;
        };
        readonly slots: ReadonlyArray<string>;
        readonly thinking: {
          readonly state: PresetSavedSettingState;
          readonly value: boolean | null | undefined;
        };
      }>;
      readonly name: string;
      readonly preservedLaneSettings: ReadonlyArray<{
        readonly lane: string;
        readonly setting: string;
      }>;
      readonly promptOverrides: ReadonlyArray<{
        readonly bytes: number;
        readonly key: string;
        readonly templateVariables: ReadonlyArray<string>;
        readonly value: string;
      }>;
      readonly skippedLanes: ReadonlyArray<{
        readonly lane: string;
        readonly reason: string;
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
  "name": "lane",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "value",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bytes",
  "storageKey": null
},
v7 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "state",
    "storageKey": null
  },
  (v5/*:: as any*/)
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v9 = [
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
                "concreteType": "PresetPreservedLaneSetting",
                "kind": "LinkedField",
                "name": "preservedLaneSettings",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "setting",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetSkippedLane",
                "kind": "LinkedField",
                "name": "skippedLanes",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  (v3/*:: as any*/)
                ],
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
                  (v4/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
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
                  (v6/*:: as any*/),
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
                    "name": "available",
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
                    "kind": "ScalarField",
                    "name": "slots",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cliSlots",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PresetIntSetting",
                    "kind": "LinkedField",
                    "name": "maxOutputTokens",
                    "plural": false,
                    "selections": (v7/*:: as any*/),
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PresetBoolSetting",
                    "kind": "LinkedField",
                    "name": "thinking",
                    "plural": false,
                    "selections": (v7/*:: as any*/),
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
              (v8/*:: as any*/),
              (v3/*:: as any*/)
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
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PresetDefaultPromptChange",
                "kind": "LinkedField",
                "name": "changes",
                "plural": true,
                "selections": [
                  (v4/*:: as any*/),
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
          (v3/*:: as any*/)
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
    "selections": (v9/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PresetDetailQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "b7077279cc18f16ed0047cd72b02b201",
    "id": null,
    "metadata": {},
    "name": "PresetDetailQuery",
    "operationKind": "query",
    "text": "query PresetDetailQuery(\n  $name: String!\n) {\n  preset(name: $name) {\n    __typename\n    ... on PresetDetailFound {\n      directory\n      preset {\n        name\n        description\n        createdAt\n        preservedLaneSettings {\n          lane\n          setting\n        }\n        skippedLanes {\n          lane\n          reason\n        }\n        promptOverrides {\n          key\n          value\n          bytes\n          templateVariables\n        }\n        instructions {\n          keeperFile\n          bytes\n          text\n        }\n        assignments {\n          keeper\n          runtime\n        }\n        lanes {\n          laneId\n          available\n          enabled\n          slots\n          cliSlots\n          maxOutputTokens {\n            state\n            value\n          }\n          thinking {\n            state\n            value\n          }\n        }\n      }\n      savedSettings {\n        status\n        reason\n      }\n      defaultPrompts {\n        status\n        changes {\n          key\n          savedSha256\n          currentSha256\n        }\n      }\n    }\n    ... on PresetDetailNotFound {\n      name\n    }\n    ... on PresetDetailUnavailable {\n      name\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "547250ea929a801830a5cacc9fbc275b";

export default node;
