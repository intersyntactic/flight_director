import 'package:checked_json/checked_json.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ModelDriver;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show DriverName;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;

/// [users]'s content, a JSON object of account name -> the OS user its model
/// driver's unit runs as, read as account -> [ModelDriver]: a model driver
/// is declared by that user. The flight director dials no driver. Throws
/// [FormatException] for a key that is not an account name, a value that is
/// not a string, or a user that is not a driver name or names another kind
/// of driver.
Map<Account, ModelDriver> modelDriversNamedByAccount(String users) {
  return {
    for (final (:key, :value, where: _) in JsonObject.decode(
      users,
    ).decodedFields((v) => v.asString()))
      _accountNamed(key): _modelDriverNamed(key, value),
  };
}

ModelDriver _modelDriverNamed(String account, String user) =>
    ModelDriver.declared(
      DriverName.parse(user) ??
          (throw FormatException(
            '$account: user "$user" is not a driver name',
          )),
    ) ??
    (throw FormatException(
      '$account: user "$user" names another kind of driver, not a '
      'model driver',
    ));

Account _accountNamed(String raw) =>
    Account.parse(raw) ?? (throw FormatException('$raw: not an account name'));
