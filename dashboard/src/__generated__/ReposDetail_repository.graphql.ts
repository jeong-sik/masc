/**
 * @generated SignedSource<<93cf3f7c5136b291e23fa69dbe70390c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ReposDetail_repository$data = {
  readonly errorMessage: string | null | undefined;
  readonly name: string;
  readonly repositoryId: string;
  readonly resolvedLocalPath: string;
  readonly slug: string | null | undefined;
  readonly status: RepositoryStatus;
  readonly updatedAt: number | null | undefined;
  readonly " $fragmentSpreads": FragmentRefs<"ReposPulls_repository">;
  readonly " $fragmentType": "ReposDetail_repository";
};
export type ReposDetail_repository$key = {
  readonly " $data"?: ReposDetail_repository$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposDetail_repository">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ReposDetail_repository",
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
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "status",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "errorMessage",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "updatedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "slug",
      "storageKey": null
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "ReposPulls_repository"
    }
  ],
  "type": "Repository",
  "abstractKey": null
};

(node as any).hash = "383692ef70121eaf6a576188cef1bccf";

export default node;
