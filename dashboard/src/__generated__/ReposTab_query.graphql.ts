/**
 * @generated SignedSource<<6ff14aca483450e1af07e226dbe2b946>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ReposTab_query$data = {
  readonly repositories: ReadonlyArray<{
    readonly name: string;
    readonly repositoryId: string;
    readonly resolvedLocalPath: string;
    readonly " $fragmentSpreads": FragmentRefs<"ReposDetail_repository" | "ReposList_repositories">;
  }>;
  readonly repositoryPulls: {
    readonly " $fragmentSpreads": FragmentRefs<"ReposList_reading" | "ReposPulls_reading">;
  };
  readonly " $fragmentType": "ReposTab_query";
};
export type ReposTab_query$key = {
  readonly " $data"?: ReposTab_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposTab_query">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ReposTab_query",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "Repository",
      "kind": "LinkedField",
      "name": "repositories",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "repositoryId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "name",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "resolvedLocalPath",
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "ReposList_repositories"
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "ReposDetail_repository"
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "RepositoryPulls",
      "kind": "LinkedField",
      "name": "repositoryPulls",
      "plural": false,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "ReposList_reading"
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "ReposPulls_reading"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};

(node as any).hash = "6bb2d91f27be15637f40f89d425602d3";

export default node;
