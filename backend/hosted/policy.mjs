// Public distribution has no operator policy or account identifiers.
// The private operator copy pins its approved project and separate hashed identities.
// None of these values can come from a client, a document, or a request header.
export const project = 'demo-nexus'
export const reviewerHash = ''
export const applicantHash = ''
export const coachIdentities = []
export function requireOperatorTarget() {
  if (!/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(project) || project.startsWith('demo-')) {
    throw Error('OPERATOR_CONFIGURATION_REQUIRED')
  }
}
