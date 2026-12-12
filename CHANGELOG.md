# Changelog

All notable changes are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/2.0.0/), and the project follows [Semantic Versioning](https://semver.org/). Until 1.0.0, a minor release may include breaking changes.

## [0.1.0] - 2026-12-11

### Added

- First release: tuwunel and a branded Element Web on one Spot instance behind CloudFront, with sign-in through a Cognito user pool.
- A reconcile timer that keeps accounts in step with Cognito: it deactivates people who are gone or disabled and sets admin from a Cognito group.
- An optional suite bar, `suite`, for Element Web.
