/**
 * @generated SignedSource<<927aa792f351febcea072017f1f41d6a>>
 * @relayHash 131b7ffc5e9d93613fb78acaba27ce14
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID e4dc7969e37fd391c1e2419b77e76ea39983cf907d6bb91ca9436a80aeb193eb

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type PromptsTabCatalogQuery$variables = Record<PropertyKey, never>;
export type PromptsTabCatalogQuery$data = {
  readonly " $fragmentSpreads": FragmentRefs<"PromptsTabCatalog_query">;
};
export type PromptsTabCatalogQuery = {
  response: PromptsTabCatalogQuery$data;
  variables: PromptsTabCatalogQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "value",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "revision",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "PromptsTabCatalogQuery",
    "selections": [
      {
        "args": null,
        "kind": "FragmentSpread",
        "name": "PromptsTabCatalog_query"
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PromptsTabCatalogQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "PromptCatalog",
        "kind": "LinkedField",
        "name": "prompts",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "PromptItem",
            "kind": "LinkedField",
            "name": "prompts",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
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
                  (v2/*:: as any*/),
                  (v0/*:: as any*/),
                  (v3/*:: as any*/)
                ],
                "storageKey": null
              },
              (v2/*:: as any*/),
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
            "concreteType": "PromptOverride",
            "kind": "LinkedField",
            "name": "heldBack",
            "plural": true,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "heldBackReason",
                "storageKey": null
              },
              (v0/*:: as any*/),
              (v1/*:: as any*/),
              (v3/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "131b7ffc5e9d93613fb78acaba27ce14",
    "id": "e4dc7969e37fd391c1e2419b77e76ea39983cf907d6bb91ca9436a80aeb193eb",
    "metadata": {},
    "name": "PromptsTabCatalogQuery",
    "operationKind": "query",
    "text": "query PromptsTabCatalogQuery {\n  ...PromptsTabCatalog_query\n}\n\nfragment PresetDetailOverrides_catalog on PromptCatalog {\n  prompts {\n    key\n    source\n    ...PresetDetailPrompt_prompt\n    id\n  }\n}\n\nfragment PresetDetailPrompt_prompt on PromptItem {\n  key\n  source\n  effective\n}\n\nfragment PromptDetail_prompt on PromptItem {\n  id\n  key\n  description\n  operatorSurface\n  source\n  effective\n  fileValue\n  filePath\n  revision\n  templateVariables\n  authoringIssues {\n    field\n    value\n    sourceFile\n  }\n  override {\n    id\n    key\n    defaultMoved\n    revision\n  }\n}\n\nfragment PromptsHeldBackText_override on PromptOverride {\n  id\n  key\n  value\n  heldBackReason\n  revision\n}\n\nfragment PromptsHeldBack_catalog on PromptCatalog {\n  heldBack {\n    id\n    heldBackReason\n    ...PromptsHeldBackText_override\n  }\n}\n\nfragment PromptsTabCatalog_query on Query {\n  prompts {\n    prompts {\n      key\n      category\n      description\n      operatorSurface\n      source\n      authoringIssues {\n        value\n      }\n      override {\n        defaultMoved\n        id\n      }\n      ...PromptDetail_prompt\n      id\n    }\n    ...PromptsHeldBack_catalog\n    ...PresetDetailOverrides_catalog\n  }\n}\n"
  }
};
})();

(node as any).hash = "44191af8485da2823a25c4a2c7074ea1";

export default node;
