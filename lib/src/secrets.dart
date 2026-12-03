/// Secrets, credentials, and `unique()` params.
library;

import 'dart:async';

import 'errors.dart';

/// What a secret is for, which decides where it may be filled: a `password`
/// goes only into a password (obscured) field; a `generic-secret` goes into
/// any editable input.
enum SecretPurpose {
  password('password'),
  genericSecret('generic-secret');

  const SecretPurpose(this.label);
  final String label;
}

/// Opaque handle of a value the model must never see. Test code cannot read
/// it: `locator.fill` and `agent.act` params accept it and the runner fills
/// the field itself.
final class Secret {
  const Secret._(this.name, this.purpose);

  /// The entry's name in `secrets`, or `<credential>.password`.
  final String name;
  final SecretPurpose purpose;

  @override
  String toString() => '<secret:$name>';

  Map<String, Object?> toJson() => {'secret': name, 'purpose': purpose.label};
}

/// A named test identity whose password stays an opaque [Secret].
final class Credential {
  const Credential._(this.name, this.username, this.password);
  final String name;
  final String username;
  final Secret password;
}

/// Resolves a secret's plaintext at fill time (a vault lookup, a TOTP).
typedef SecretProvider = FutureOr<String> Function();

/// One `config.credentials` entry.
final class CredentialConfig {
  const CredentialConfig({required this.username, required this.password});
  final String username;

  /// A `String` or a [SecretProvider].
  final Object password;
}

/// The fewest characters a static secret value may have: redaction rewrites
/// every occurrence of it, so a shorter one would take ordinary text with it.
const minSecretLength = 6;

/// The name of a credential's password handle: `admin.password`.
String credentialSecretName(String credential) => '$credential.password';

/// The secrets and credentials of the active config, by name.
final class SecretVault {
  SecretVault({Map<String, Object> secrets = const {}, Map<String, CredentialConfig> credentials = const {}}) {
    for (final MapEntry(:key, :value) in secrets.entries) {
      _check(key, value);
      _sources[key] = value;
    }
    for (final MapEntry(:key, :value) in credentials.entries) {
      _check(credentialSecretName(key), value.password);
      _sources[credentialSecretName(key)] = value.password;
      _credentials[key] = value;
    }
  }

  final Map<String, Object> _sources = {};
  final Map<String, CredentialConfig> _credentials = {};
  final Map<String, String> _resolved = {};

  static void _check(String name, Object value) {
    if (value is String) {
      if (value.runes.length < minSecretLength) {
        throw TestError(
          TestErrorCode.invalidConfig,
          'secret "$name" must be at least $minSecretLength characters (or a provider function)',
        );
      }
      return;
    }
    if (value is! SecretProvider && value is! Function) {
      throw TestError(TestErrorCode.invalidConfig, 'secret "$name" must be a String or a provider function');
    }
  }

  bool has(String name) => _sources.containsKey(name);

  Secret secret(String name) {
    if (!_sources.containsKey(name)) {
      final credential = _credentials.containsKey(name) ? ' (did you mean credentials.user("$name").password?)' : '';
      throw AgentError(AgentErrorCode.secretUnavailable, 'no secret named "$name" is configured$credential');
    }
    final purpose = _credentials.keys.any((c) => credentialSecretName(c) == name)
        ? SecretPurpose.password
        : SecretPurpose.genericSecret;
    return Secret._(name, purpose);
  }

  Credential credential(String name) {
    final config = _credentials[name];
    if (config == null) {
      throw AgentError(AgentErrorCode.authCredentialUnavailable, 'no credential named "$name" is configured');
    }
    return Credential._(name, config.username, Secret._(credentialSecretName(name), SecretPurpose.password));
  }

  /// The plaintext of [secret], resolved now. Never log or send it.
  Future<String> reveal(Secret secret) async {
    final source = _sources[secret.name];
    if (source == null) {
      throw AgentError(AgentErrorCode.secretUnavailable, 'secret "${secret.name}" is not configured');
    }
    final value = source is String ? source : await (source as dynamic)() as String;
    if (value.isEmpty) {
      throw AgentError(AgentErrorCode.secretUnavailable, 'secret "${secret.name}" resolved to an empty value');
    }
    _resolved[secret.name] = value;
    return value;
  }

  /// Every value known so far, static ones and those a provider resolved, by name.
  Map<String, String> get knownValues => {
    for (final MapEntry(:key, :value) in _sources.entries)
      if (value is String) key: value,
    ..._resolved,
  };

  /// [text] with every known secret value replaced by `<secret:name>`.
  String redact(String text) {
    var out = text;
    final values = knownValues.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
    for (final MapEntry(:key, :value) in values) {
      if (value.isEmpty) continue;
      out = out.replaceAll(value, '<secret:$key>');
    }
    return out;
  }
}

SecretVault _vault = SecretVault();

/// Installs the active vault; the config does this when it is used.
void installSecretVault(SecretVault vault) => _vault = vault;

/// The active vault.
SecretVault get secretVault => _vault;

/// `secrets.get(name)` hands a test the opaque handle of a configured secret.
final class Secrets {
  const Secrets._();
  Secret get(String name) => _vault.secret(name);
}

/// `credentials.user(name)` resolves a named account without its password.
final class Credentials {
  const Credentials._();
  Credential user(String name) => _vault.credential(name);
}

const secrets = Secrets._();
const credentials = Credentials._();

/// A string param that differs on every run: the model sees [value], the
/// replay cache records a slot in its place.
final class Unique {
  const Unique._(this.value);
  final String value;

  @override
  String toString() => value;
}

/// Marks a value that is different on every run, so the cache can replay
/// the step that types it.
Unique unique(String value) => Unique._(value);

bool isUnique(Object? value) => value is Unique;
