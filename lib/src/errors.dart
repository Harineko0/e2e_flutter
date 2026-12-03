/// Errors thrown by e2e: [AgentError] for a failed or blocked step, and
/// [TestError] for everything the runner itself refuses.
library;

/// The codes an [AgentError] carries. They match the npm package's
/// `AgentErrorCode` one to one.
abstract final class AgentErrorCode {
  static const authCredentialUnavailable = 'AUTH_CREDENTIAL_UNAVAILABLE';
  static const authCredentialInvalid = 'AUTH_CREDENTIAL_INVALID';
  static const secretUnavailable = 'SECRET_UNAVAILABLE';
  static const authenticationFailed = 'AUTHENTICATION_FAILED';
  static const environmentUnavailable = 'ENVIRONMENT_UNAVAILABLE';
  static const seedDataMissing = 'SEED_DATA_MISSING';
  static const testSetupFailed = 'TEST_SETUP_FAILED';
  static const modelUnavailable = 'MODEL_UNAVAILABLE';
  static const modelRefused = 'MODEL_REFUSED';
  static const modelProviderFailed = 'MODEL_PROVIDER_FAILED';
  static const contextOverflow = 'CONTEXT_OVERFLOW';
  static const modelOutputInvalid = 'MODEL_OUTPUT_INVALID';
  static const appUnreachable = 'APP_UNREACHABLE';
  static const appAlreadyRunning = 'APP_ALREADY_RUNNING';
  static const appNotOpen = 'APP_NOT_OPEN';
  static const locatorNotFound = 'LOCATOR_NOT_FOUND';
  static const locatorAmbiguous = 'LOCATOR_AMBIGUOUS';
  static const actionFailed = 'ACTION_FAILED';
  static const automationUnsupported = 'AUTOMATION_UNSUPPORTED';
  static const policyDenied = 'POLICY_DENIED';
  static const stepBudgetExhausted = 'STEP_BUDGET_EXHAUSTED';
  static const stepTimeout = 'STEP_TIMEOUT';
  static const stepNoConclusion = 'STEP_NO_CONCLUSION';
  static const assertionFailed = 'ASSERTION_FAILED';
  static const assertionInconclusive = 'ASSERTION_INCONCLUSIVE';
  static const replayStale = 'REPLAY_STALE';
  static const cancelled = 'CANCELLED';

  static const all = <String>{
    authCredentialUnavailable,
    authCredentialInvalid,
    secretUnavailable,
    authenticationFailed,
    environmentUnavailable,
    seedDataMissing,
    testSetupFailed,
    modelUnavailable,
    modelRefused,
    modelProviderFailed,
    contextOverflow,
    modelOutputInvalid,
    appUnreachable,
    appAlreadyRunning,
    appNotOpen,
    locatorNotFound,
    locatorAmbiguous,
    actionFailed,
    automationUnsupported,
    policyDenied,
    stepBudgetExhausted,
    stepTimeout,
    stepNoConclusion,
    assertionFailed,
    assertionInconclusive,
    replayStale,
    cancelled,
  };

  /// Codes a model may name in a verdict.
  static const modelCodes = <String>[
    authCredentialUnavailable,
    authCredentialInvalid,
    authenticationFailed,
    environmentUnavailable,
    seedDataMissing,
    testSetupFailed,
    appUnreachable,
    actionFailed,
    automationUnsupported,
    assertionFailed,
    assertionInconclusive,
    appNotOpen,
    policyDenied,
  ];

  /// Codes a `blocked` verdict accepts: what stops a step before a product verdict.
  static const blockable = <String>{
    authCredentialUnavailable,
    authCredentialInvalid,
    authenticationFailed,
    environmentUnavailable,
    seedDataMissing,
    testSetupFailed,
    appUnreachable,
    automationUnsupported,
    appNotOpen,
    policyDenied,
  };
}

/// The status a step ended with.
enum StepVerdictStatus { passed, failed, blocked }

/// A failed or blocked agent, locator, or assertion step.
class AgentError implements Exception {
  AgentError(this.code, this.message, {this.status, this.details, this.cause});

  /// One of [AgentErrorCode].
  final String code;
  final String message;

  /// `failed` or `blocked` when a verdict ended the step.
  final StepVerdictStatus? status;

  /// Extra lines for the report: the locator, the last screen, the transcript.
  final String? details;
  final Object? cause;

  @override
  String toString() {
    final head = 'AgentError [$code]: $message';
    return details == null || details!.isEmpty ? head : '$head\n$details';
  }
}

/// Whether [error] is an [AgentError], optionally with [code].
bool isAgentError(Object? error, [String? code]) => error is AgentError && (code == null || error.code == code);

/// Codes a [TestError] carries.
abstract final class TestErrorCode {
  static const invalidArgument = 'INVALID_ARGUMENT';
  static const invalidConfig = 'INVALID_CONFIG';
  static const collectionError = 'COLLECTION_ERROR';
  static const unsupportedCapability = 'UNSUPPORTED_CAPABILITY';
  static const unexpectedPass = 'UNEXPECTED_PASS';
  static const stepNotAwaited = 'STEP_NOT_AWAITED';
  static const testTimeout = 'TEST_TIMEOUT';
  static const engineFailure = 'ENGINE_FAILURE';
}

/// An error of the runner itself: a bad argument, config, or capability.
class TestError implements Exception {
  TestError(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'TestError [$code]: $message';
}

/// Thrown by `test.skip()` inside a running test; the runner reports it as skipped.
class TestSkipped implements Exception {
  TestSkipped(this.reason, {this.fixme = false});
  final String? reason;
  final bool fixme;

  @override
  String toString() => 'skipped${reason == null ? '' : ': $reason'}';
}
