/**
 * @generated SignedSource<<7167507e8c727f82baf94f02acc827c6>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PullsTokenFileError = "CONTROL_CHARACTER" | "EMPTY" | "JSON_DOCUMENT" | "MISSING" | "NOT_AN_OWNED_REGULAR_FILE" | "NOT_PRIVATE" | "RELATIVE_PATH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ReposPulls_reading$data = {
  readonly keepers: {
    readonly __typename: "PullsKeepersListFailed";
    readonly reason: string;
  } | {
    readonly __typename: "PullsKeepersNotListed";
    readonly __typename: "PullsKeepersNotListed";
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly reader: {
    readonly __typename: "PullsReaderDeclarationInvalid";
    readonly reason: string;
  } | {
    readonly __typename: "PullsReaderNotDeclared";
    readonly __typename: "PullsReaderNotDeclared";
  } | {
    readonly __typename: "PullsReaderReady";
    readonly __typename: "PullsReaderReady";
  } | {
    readonly __typename: "PullsReaderTokenUnreadable";
    readonly error: PullsTokenFileError;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly repositoriesError: string | null | undefined;
  readonly " $fragmentType": "ReposPulls_reading";
};
export type ReposPulls_reading$key = {
  readonly " $data"?: ReposPulls_reading$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposPulls_reading">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ReposPulls_reading",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "repositoriesError",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "reader",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "PullsReaderDeclarationInvalid",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "error",
              "storageKey": null
            }
          ],
          "type": "PullsReaderTokenUnreadable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "keepers",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": (v1/*:: as any*/),
          "type": "PullsKeepersListFailed",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "RepositoryPulls",
  "abstractKey": null
};
})();

(node as any).hash = "4cef438897cf997429703a7ab1700524";

export default node;
