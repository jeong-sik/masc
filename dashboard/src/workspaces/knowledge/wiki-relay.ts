import { graphql } from 'relay-runtime'

export const wikiTabSaveMutation = graphql`
  mutation WikiTabSaveMutation($input: SaveWikiPageInput!) {
    saveWikiPage(input: $input) {
      __typename
      ... on SaveWikiPageSuccess {
        action
        revision
        sha256
        warnings
        savedPage: page {
          ...WikiPageDetail_page
          ...WikiUnsavedDrafts_page
        }
      }
      ... on SaveWikiPageConflict {
        currentPage: page {
          ...WikiPageDetail_page
          ...WikiUnsavedDrafts_page
        }
      }
      ... on SaveWikiPageValidationFailure {
        message
      }
      ... on SaveWikiPageUnavailable {
        message
      }
    }
  }
`
