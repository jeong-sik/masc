/**
 * @generated SignedSource<<25f0cedaafc94406dca4db28b2e117c3>>
 * @relayHash 8ba08804cb2b787b08a9d39521c64bf4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8535ff4d4dd7c3d9bc6ec41219211c4fee88f06aec8ff1e968ad07602e9200af

import { ConcreteRequest } from 'relay-runtime';
export type LaneAddonApplicationKind = "APPLIED" | "CLEANING" | "FAILED" | "INACTIVE" | "STARTING" | "UNKNOWN" | "%future added value";
export type LaneAddonCategory = "ANALYSIS" | "BROWSER" | "EXECUTION_ENVIRONMENT" | "EXTERNAL_COMMUNICATIONS" | "MEMORY_JUDGMENT" | "VOICE_MEDIA" | "%future added value";
export type LaneAddonRowKind = "EVENT" | "RELATION" | "VALUE" | "%future added value";
export type LaneAddonsRelayQuery$variables = {
  includeRetained?: boolean | null | undefined;
};
export type LaneAddonsRelayQuery$data = {
  readonly laneAddons: {
    readonly __typename: "LaneAddonsSnapshot";
    readonly configuration: {
      readonly complete: boolean;
      readonly declarations: ReadonlyArray<{
        readonly application: {
          readonly instanceId: string | null | undefined;
          readonly kind: LaneAddonApplicationKind;
          readonly messages: ReadonlyArray<string>;
        };
        readonly appliedRevision: string | null | undefined;
        readonly bindingJson: string | null | undefined;
        readonly declarationId: string;
        readonly desiredRevision: string | null | undefined;
        readonly enabled: boolean;
        readonly instanceId: string | null | undefined;
        readonly packageJson: string | null | undefined;
        readonly runId: string | null | undefined;
        readonly sourcePath: string;
        readonly sourceRevision: string | null | undefined;
        readonly title: string | null | undefined;
        readonly uiCategory: LaneAddonCategory | null | undefined;
        readonly visibilityJson: string | null | undefined;
        readonly webhookActions: ReadonlyArray<string>;
        readonly webhookOutputs: ReadonlyArray<string>;
      }>;
      readonly directory: string;
      readonly issues: ReadonlyArray<{
        readonly declarationId: string | null | undefined;
        readonly message: string;
        readonly sourcePath: string;
      }>;
    } | null | undefined;
    readonly coverage: ReadonlyArray<{
      readonly complete: boolean;
      readonly cursor: string | null | undefined;
      readonly detail: string | null | undefined;
      readonly incarnation: string;
      readonly sourceId: string;
    }>;
    readonly instances: ReadonlyArray<{
      readonly rawJson: string;
    }>;
    readonly rows: ReadonlyArray<{
      readonly actor: string | null | undefined;
      readonly clock: {
        readonly domain: string;
        readonly value: string;
      } | null | undefined;
      readonly evidence: ReadonlyArray<{
        readonly sha256: string | null | undefined;
        readonly uri: string;
      }>;
      readonly fieldsJson: string;
      readonly kind: LaneAddonRowKind;
      readonly laneId: string;
      readonly observedAt: number;
      readonly relatedIds: ReadonlyArray<string>;
      readonly rowId: string;
      readonly subjectId: string;
      readonly title: string;
    }>;
  } | {
    readonly __typename: "LaneAddonsUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type LaneAddonsRelayQuery = {
  response: LaneAddonsRelayQuery$data;
  variables: LaneAddonsRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "includeRetained"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "complete",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sourcePath",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "declarationId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "title",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "instanceId",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v8 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "includeRetained",
        "variableName": "includeRetained"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "laneAddons",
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
            "concreteType": "LaneAddonConfiguration",
            "kind": "LinkedField",
            "name": "configuration",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "directory",
                "storageKey": null
              },
              (v1/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneAddonConfigurationIssue",
                "kind": "LinkedField",
                "name": "issues",
                "plural": true,
                "selections": [
                  (v2/*:: as any*/),
                  (v3/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "message",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneAddonDeclarationSummary",
                "kind": "LinkedField",
                "name": "declarations",
                "plural": true,
                "selections": [
                  (v3/*:: as any*/),
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "enabled",
                    "storageKey": null
                  },
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "runId",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sourceRevision",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "desiredRevision",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "appliedRevision",
                    "storageKey": null
                  },
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "uiCategory",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "LaneAddonApplication",
                    "kind": "LinkedField",
                    "name": "application",
                    "plural": false,
                    "selections": [
                      (v6/*:: as any*/),
                      (v5/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "messages",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "webhookOutputs",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "webhookActions",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "packageJson",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "visibilityJson",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "bindingJson",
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
            "concreteType": "LaneAddonInstance",
            "kind": "LinkedField",
            "name": "instances",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "rawJson",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneAddonRow",
            "kind": "LinkedField",
            "name": "rows",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "rowId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "laneId",
                "storageKey": null
              },
              (v6/*:: as any*/),
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "observedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "subjectId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneAddonClock",
                "kind": "LinkedField",
                "name": "clock",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "domain",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "value",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "actor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "fieldsJson",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "LaneAddonEvidence",
                "kind": "LinkedField",
                "name": "evidence",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "uri",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "sha256",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "relatedIds",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "LaneAddonCoverage",
            "kind": "LinkedField",
            "name": "coverage",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sourceId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "incarnation",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cursor",
                "storageKey": null
              },
              (v1/*:: as any*/),
              (v7/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "type": "LaneAddonsSnapshot",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v7/*:: as any*/)
        ],
        "type": "LaneAddonsUnavailable",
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
    "name": "LaneAddonsRelayQuery",
    "selections": (v8/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "LaneAddonsRelayQuery",
    "selections": (v8/*:: as any*/)
  },
  "params": {
    "cacheID": "8ba08804cb2b787b08a9d39521c64bf4",
    "id": "8535ff4d4dd7c3d9bc6ec41219211c4fee88f06aec8ff1e968ad07602e9200af",
    "metadata": {},
    "name": "LaneAddonsRelayQuery",
    "operationKind": "query",
    "text": "query LaneAddonsRelayQuery(\n  $includeRetained: Boolean\n) {\n  laneAddons(includeRetained: $includeRetained) {\n    __typename\n    ... on LaneAddonsSnapshot {\n      configuration {\n        directory\n        complete\n        issues {\n          sourcePath\n          declarationId\n          message\n        }\n        declarations {\n          declarationId\n          sourcePath\n          enabled\n          title\n          runId\n          sourceRevision\n          desiredRevision\n          appliedRevision\n          instanceId\n          uiCategory\n          application {\n            kind\n            instanceId\n            messages\n          }\n          webhookOutputs\n          webhookActions\n          packageJson\n          visibilityJson\n          bindingJson\n        }\n      }\n      instances {\n        rawJson\n      }\n      rows {\n        rowId\n        laneId\n        kind\n        title\n        observedAt\n        subjectId\n        clock {\n          domain\n          value\n        }\n        actor\n        fieldsJson\n        evidence {\n          uri\n          sha256\n        }\n        relatedIds\n      }\n      coverage {\n        sourceId\n        incarnation\n        cursor\n        complete\n        detail\n      }\n    }\n    ... on LaneAddonsUnavailable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7b7796c149a8df628065c05a085e7126";

export default node;
