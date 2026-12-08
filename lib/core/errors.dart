import 'dart:async' show TimeoutException;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;

/// A plain-words message for a failed server call. Permission errors and
/// sign-in problems get their own text, so they aren't blamed on the
/// internet; anything else gets [fallback].
String errorText(Object e, String fallback) {
  if (e is TimeoutException) return "Couldn't reach the server. Check your internet.";
  if (e is! FirebaseException) return fallback;
  return switch (e.code) {
    'permission-denied' => "You don't have permission to do that here. If you think you should, try again later.",
    'unauthenticated' => 'Please sign in again, then try.',
    'not-found' => 'That no longer exists. It may have been deleted.',
    'resource-exhausted' => 'Too many tries. Wait a minute, then try again.',
    'unavailable' || 'deadline-exceeded' => "Couldn't reach the server. Check your internet.",
    _ => fallback,
  };
}
