// ---------------------------------------------------------------------------
// Core models shared by the Cargoo client app and the Cargoo driver app.
//
// Every class here maps to one Supabase table. `fromMap` turns a row returned
// by supabase_flutter (a Map<String, dynamic> keyed by the snake_case column
// names) into a Dart object.
//
// Models never talk to the network. All queries live in `lib/services/`.
// ---------------------------------------------------------------------------

/// A passenger / cargo customer. Maps to the `users` table.
///
/// `userId` is the same uuid as the Supabase Auth user (`auth.uid()`). The
/// row-level-security policies compare `auth.uid()` with `user_id`, so the
/// profile row must be created with the Auth user's id (see `AuthApi`).
class UserModel {
  final String userId;
  final String name;
  final String surname;
  final String email;
  final String phone;

  const UserModel({
    required this.userId,
    required this.name,
    this.surname = '',
    required this.email,
    this.phone = '',
  });

  /// "Name Surname", or just the name when there is no surname.
  String get fullName => surname.isEmpty ? name : '$name $surname';

  /// Builds an [UserModel] from a row of the `users` table.
  factory UserModel.fromMap(Map<String, dynamic> map) => UserModel(
        userId: map['user_id'] as String,
        name: map['name'] as String? ?? '',
        surname: map['surname'] as String? ?? '',
        email: map['email'] as String? ?? '',
        phone: map['phone'] as String? ?? '',
      );

  /// The columns to send when inserting this user into `users`.
  /// `created_at` is filled by the database.
  Map<String, dynamic> toInsertMap() => {
        'user_id': userId,
        'name': name,
        'surname': surname,
        'email': email,
        'phone': phone,
      };
}
