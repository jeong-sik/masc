/**
 * @generated SignedSource<<cef43e994818700d470656410ce84cee>>
 * @relayHash 9c623c54376d69a9b71b08f72aecc5ab
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 95b0be21f42d78d72e15e49782be27e3eee2bc1dcd95b37cd7f1d18d623af492

import { ConcreteRequest } from 'relay-runtime';
export type WikiTabLinkedPageQuery$variables = {
  slug: string;
};
export type WikiTabLinkedPageQuery$data = {
  readonly wikiPages: ReadonlyArray<{
    readonly id: string;
  } | null | undefined>;
};
export type WikiTabLinkedPageQuery = {
  response: WikiTabLinkedPageQuery$data;
  variables: WikiTabLinkedPageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "slug"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "items": [
          {
            "kind": "Variable",
            "name": "slugs.0",
            "variableName": "slug"
          }
        ],
        "kind": "ListValue",
        "name": "slugs"
      }
    ],
    "concreteType": "WikiPage",
    "kind": "LinkedField",
    "name": "wikiPages",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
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
    "name": "WikiTabLinkedPageQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WikiTabLinkedPageQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "9c623c54376d69a9b71b08f72aecc5ab",
    "id": "95b0be21f42d78d72e15e49782be27e3eee2bc1dcd95b37cd7f1d18d623af492",
    "metadata": {},
    "name": "WikiTabLinkedPageQuery",
    "operationKind": "query",
    "text": "query WikiTabLinkedPageQuery(\n  $slug: String!\n) {\n  wikiPages(slugs: [$slug]) {\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "4a2e6c3330b6f7c83c5d1ee54e3e6575";

export default node;
