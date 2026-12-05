"""Password policy checker, used by the security checks of the project.

The policy comes from the personal variant (see terraform/terraform.tfvars):
minimum length 14, a symbol is NOT required. Both values are configurable with
PASSWORD_MIN_LENGTH and PASSWORD_REQUIRE_SYMBOL so the same checker is used by
the API, by the CI password test and by the generated DB passwords.
"""

import string

# fmt: off
COMMON_PASSWORDS = {
    "password", "password1", "password123", "123456", "12345678", "123456789",
    "qwerty", "qwerty123", "admin", "admin123", "letmein", "welcome", "welcome1",
    "iloveyou", "monkey", "dragon", "football", "abc123", "111111", "postgres",
    "mysql", "root", "changeme", "secret", "passw0rd", "p@ssw0rd", "narxoz",
}
# fmt: on

DEFAULT_MIN_LENGTH = 14
DEFAULT_REQUIRE_SYMBOL = False


def check_password(
    password: str,
    min_length: int = DEFAULT_MIN_LENGTH,
    require_symbol: bool = DEFAULT_REQUIRE_SYMBOL,
) -> dict:
    rules = {
        "min_length": len(password) >= min_length,
        "has_upper": any(c.isupper() for c in password),
        "has_lower": any(c.islower() for c in password),
        "has_digit": any(c.isdigit() for c in password),
        "has_symbol": any(c in string.punctuation for c in password),
        "not_common": password.lower() not in COMMON_PASSWORDS,
    }
    # has_symbol is always reported, but only enforced when the policy asks for it.
    required = [name for name in rules if name != "has_symbol" or require_symbol]
    return {
        "ok": all(rules[name] for name in required),
        "min_length": min_length,
        "require_symbol": require_symbol,
        "required_rules": required,
        "rules": rules,
    }
