/**
 * @generated SignedSource<<172938fb28b288f6448d01736923488b>>
 * @relayHash ca7f65f450567fe9bed01879a2b11e35
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f365ebe2a163e2a7c47aaef299034f84ae6854f205914a6438ccf00964c72361

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptCuratorRefreshState = "NO_OWNER" | "QUEUED" | "UNAVAILABLE" | "%future added value";
export type PromptSource = "FILE" | "MISSING" | "OVERRIDE" | "%future added value";
export type DeletePromptOverrideInput = {
  expectedRevision: string;
  overrideId: string;
};
export type PromptWritesDeleteMutation$variables = {
  input: DeletePromptOverrideInput;
};
export type PromptWritesDeleteMutation$data = {
  readonly deletePromptOverride: {
    readonly __typename: "PromptOverrideDeleted";
    readonly curatorRefresh: {
      readonly detail: string | null | undefined;
      readonly state: PromptCuratorRefreshState;
    } | null | undefined;
    readonly deletedId: string;
    readonly prompt: {
      readonly source: PromptSource;
      readonly " $fragmentSpreads": FragmentRefs<"PromptWritesAnswer_prompt">;
    } | null | undefined;
  } | {
    readonly __typename: "PromptOverrideMoved";
    readonly prompt: {
      readonly " $fragmentSpreads": FragmentRefs<"PromptWritesAnswer_prompt">;
    } | null | undefined;
  } | {
    readonly __typename: "PromptOverrideRefused";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PromptWritesDeleteMutation = {
  response: PromptWritesDeleteMutation$data;
  variables: PromptWritesDeleteMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "input"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "input",
    "variableName": "input"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "deletedId",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v5 = {
  "args": null,
  "kind": "FragmentSpread",
  "name": "PromptWritesAnswer_prompt"
},
v6 = {
  "alias": null,
  "args": null,
  "concreteType": "PromptCuratorRefresh",
  "kind": "LinkedField",
  "name": "curatorRefresh",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "state",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "detail",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v7 = {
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
  "type": "PromptOverrideRefused",
  "abstractKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "category",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "description",
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "operatorSurface",
  "storageKey": null
},
v12 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "value",
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "concreteType": "PromptAuthoringIssue",
  "kind": "LinkedField",
  "name": "authoringIssues",
  "plural": true,
  "selections": [
    (v12/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "field",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "sourceFile",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "concreteType": "PromptOverride",
  "kind": "LinkedField",
  "name": "override",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "defaultMoved",
      "storageKey": null
    },
    (v14/*:: as any*/),
    (v8/*:: as any*/),
    (v15/*:: as any*/),
    (v12/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "heldBackReason",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v17 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "effective",
  "storageKey": null
},
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "fileValue",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "filePath",
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "templateVariables",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PromptWritesDeleteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "deletePromptOverride",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "PromptItem",
                "kind": "LinkedField",
                "name": "prompt",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  (v5/*:: as any*/)
                ],
                "storageKey": null
              },
              (v6/*:: as any*/)
            ],
            "type": "PromptOverrideDeleted",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PromptItem",
                "kind": "LinkedField",
                "name": "prompt",
                "plural": false,
                "selections": [
                  (v5/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "PromptOverrideMoved",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PromptWritesDeleteMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "deletePromptOverride",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "filters": null,
                "handle": "deleteRecord",
                "key": "",
                "kind": "ScalarHandle",
                "name": "deletedId"
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PromptItem",
                "kind": "LinkedField",
                "name": "prompt",
                "plural": false,
                "selections": [
                  (v4/*:: as any*/),
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v13/*:: as any*/),
                  (v16/*:: as any*/),
                  (v14/*:: as any*/),
                  (v17/*:: as any*/),
                  (v18/*:: as any*/),
                  (v19/*:: as any*/),
                  (v15/*:: as any*/),
                  (v20/*:: as any*/)
                ],
                "storageKey": null
              },
              (v6/*:: as any*/)
            ],
            "type": "PromptOverrideDeleted",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "PromptItem",
                "kind": "LinkedField",
                "name": "prompt",
                "plural": false,
                "selections": [
                  (v8/*:: as any*/),
                  (v9/*:: as any*/),
                  (v10/*:: as any*/),
                  (v11/*:: as any*/),
                  (v4/*:: as any*/),
                  (v13/*:: as any*/),
                  (v16/*:: as any*/),
                  (v14/*:: as any*/),
                  (v17/*:: as any*/),
                  (v18/*:: as any*/),
                  (v19/*:: as any*/),
                  (v15/*:: as any*/),
                  (v20/*:: as any*/)
                ],
                "storageKey": null
              }
            ],
            "type": "PromptOverrideMoved",
            "abstractKey": null
          },
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "ca7f65f450567fe9bed01879a2b11e35",
    "id": "f365ebe2a163e2a7c47aaef299034f84ae6854f205914a6438ccf00964c72361",
    "metadata": {},
    "name": "PromptWritesDeleteMutation",
    "operationKind": "mutation",
    "text": "mutation PromptWritesDeleteMutation(\n  $input: DeletePromptOverrideInput!\n) {\n  deletePromptOverride(input: $input) {\n    __typename\n    ... on PromptOverrideDeleted {\n      deletedId\n      prompt {\n        source\n        ...PromptWritesAnswer_prompt\n        id\n      }\n      curatorRefresh {\n        state\n        detail\n      }\n    }\n    ... on PromptOverrideMoved {\n      prompt {\n        ...PromptWritesAnswer_prompt\n        id\n      }\n    }\n    ... on PromptOverrideRefused {\n      reason\n    }\n  }\n}\n\nfragment PresetDetailPrompt_prompt on PromptItem {\n  key\n  source\n  effective\n}\n\nfragment PromptDetail_prompt on PromptItem {\n  id\n  key\n  description\n  operatorSurface\n  source\n  effective\n  fileValue\n  filePath\n  revision\n  templateVariables\n  authoringIssues {\n    field\n    value\n    sourceFile\n  }\n  override {\n    id\n    key\n    defaultMoved\n    revision\n  }\n}\n\nfragment PromptWritesAnswer_prompt on PromptItem {\n  ...PromptsTabPrompt_prompt\n  ...PromptDetail_prompt\n  ...PresetDetailPrompt_prompt\n  override {\n    ...PromptsHeldBackText_override\n    id\n  }\n}\n\nfragment PromptsHeldBackText_override on PromptOverride {\n  id\n  key\n  value\n  heldBackReason\n  revision\n}\n\nfragment PromptsTabPrompt_prompt on PromptItem {\n  key\n  category\n  description\n  operatorSurface\n  source\n  authoringIssues {\n    value\n  }\n  override {\n    defaultMoved\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "28fca3370b4a907d9156fc114bea6a29";

export default node;
