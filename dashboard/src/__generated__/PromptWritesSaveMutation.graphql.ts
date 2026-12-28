/**
 * @generated SignedSource<<e28e950df915527afc9e1536f596bc40>>
 * @relayHash ba1f9c8f0dcba375836f2a6ec8a0b4d1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4678994aab13665d0793c13cfc478ce957882bf490a78ad57f0e0469b0bc06b6

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptCuratorRefreshState = "NO_OWNER" | "QUEUED" | "UNAVAILABLE" | "%future added value";
export type SavePromptOverrideInput = {
  expectedRevision: string;
  promptId: string;
  value: string;
};
export type PromptWritesSaveMutation$variables = {
  input: SavePromptOverrideInput;
};
export type PromptWritesSaveMutation$data = {
  readonly savePromptOverride: {
    readonly __typename: "PromptOverrideMoved";
    readonly prompt: {
      readonly " $fragmentSpreads": FragmentRefs<"PromptWritesAnswer_prompt">;
    } | null | undefined;
  } | {
    readonly __typename: "PromptOverrideRefused";
    readonly reason: string;
  } | {
    readonly __typename: "PromptOverrideSaved";
    readonly curatorRefresh: {
      readonly detail: string | null | undefined;
      readonly state: PromptCuratorRefreshState;
    } | null | undefined;
    readonly prompt: {
      readonly " $fragmentSpreads": FragmentRefs<"PromptWritesAnswer_prompt">;
    } | null | undefined;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PromptWritesSaveMutation = {
  response: PromptWritesSaveMutation$data;
  variables: PromptWritesSaveMutation$variables;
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
  "concreteType": "PromptItem",
  "kind": "LinkedField",
  "name": "prompt",
  "plural": false,
  "selections": [
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "PromptWritesAnswer_prompt"
    }
  ],
  "storageKey": null
},
v4 = {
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
v5 = {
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
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "value",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "PromptItem",
  "kind": "LinkedField",
  "name": "prompt",
  "plural": false,
  "selections": [
    (v6/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "category",
      "storageKey": null
    },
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
      "name": "operatorSurface",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "source",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "PromptAuthoringIssue",
      "kind": "LinkedField",
      "name": "authoringIssues",
      "plural": true,
      "selections": [
        (v7/*:: as any*/),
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
    {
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
        (v8/*:: as any*/),
        (v6/*:: as any*/),
        (v9/*:: as any*/),
        (v7/*:: as any*/),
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
    (v8/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "effective",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "fileValue",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "filePath",
      "storageKey": null
    },
    (v9/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "templateVariables",
      "storageKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PromptWritesSaveMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePromptOverride",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/),
              (v4/*:: as any*/)
            ],
            "type": "PromptOverrideSaved",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v3/*:: as any*/)
            ],
            "type": "PromptOverrideMoved",
            "abstractKey": null
          },
          (v5/*:: as any*/)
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
    "name": "PromptWritesSaveMutation",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": null,
        "kind": "LinkedField",
        "name": "savePromptOverride",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v10/*:: as any*/),
              (v4/*:: as any*/)
            ],
            "type": "PromptOverrideSaved",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v10/*:: as any*/)
            ],
            "type": "PromptOverrideMoved",
            "abstractKey": null
          },
          (v5/*:: as any*/)
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "ba1f9c8f0dcba375836f2a6ec8a0b4d1",
    "id": "4678994aab13665d0793c13cfc478ce957882bf490a78ad57f0e0469b0bc06b6",
    "metadata": {},
    "name": "PromptWritesSaveMutation",
    "operationKind": "mutation",
    "text": "mutation PromptWritesSaveMutation(\n  $input: SavePromptOverrideInput!\n) {\n  savePromptOverride(input: $input) {\n    __typename\n    ... on PromptOverrideSaved {\n      prompt {\n        ...PromptWritesAnswer_prompt\n        id\n      }\n      curatorRefresh {\n        state\n        detail\n      }\n    }\n    ... on PromptOverrideMoved {\n      prompt {\n        ...PromptWritesAnswer_prompt\n        id\n      }\n    }\n    ... on PromptOverrideRefused {\n      reason\n    }\n  }\n}\n\nfragment PresetDetailPrompt_prompt on PromptItem {\n  key\n  source\n  effective\n}\n\nfragment PromptDetail_prompt on PromptItem {\n  id\n  key\n  description\n  operatorSurface\n  source\n  effective\n  fileValue\n  filePath\n  revision\n  templateVariables\n  authoringIssues {\n    field\n    value\n    sourceFile\n  }\n  override {\n    id\n    key\n    defaultMoved\n    revision\n  }\n}\n\nfragment PromptWritesAnswer_prompt on PromptItem {\n  ...PromptsTabPrompt_prompt\n  ...PromptDetail_prompt\n  ...PresetDetailPrompt_prompt\n  override {\n    ...PromptsHeldBackText_override\n    id\n  }\n}\n\nfragment PromptsHeldBackText_override on PromptOverride {\n  id\n  key\n  value\n  heldBackReason\n  revision\n}\n\nfragment PromptsTabPrompt_prompt on PromptItem {\n  key\n  category\n  description\n  operatorSurface\n  source\n  authoringIssues {\n    value\n  }\n  override {\n    defaultMoved\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "27d6bcd04b02e6a3cc227b925eb234b9";

export default node;
