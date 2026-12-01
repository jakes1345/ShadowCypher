#pragma once
#include <QByteArray>
#include <QString>
#include <QUrl>

namespace shadow {

// Have I Been Pwned's Pwned Passwords, asked the private way (k-anonymity): the password's
// SHA-1 is worked out here, only its first five hex characters are sent, and the service
// answers with every leaked hash that starts with them; the match is found here. Neither
// the password nor its full hash leaves the computer. https://haveibeenpwned.com/API/v3#PwnedPasswords
namespace PwnedPasswords {

struct Split { QString prefix; QString suffix; };

// The upper-case SHA-1 of password (UTF-8), split after five characters.
Split split(const QString& password);

// The range request for prefix. Ask with the header "Add-Padding: true", so the answer's
// size does not hint at the prefix; padded entries carry a count of 0.
QUrl rangeUrl(const QString& prefix);

// How many times the hash ending in suffix appears in a range response ("SUFFIX:COUNT"
// lines); 0 when it does not.
qint64 count(const QString& suffix, const QByteArray& response);

// What to tell the person.
QString verdict(qint64 count);

}  // namespace PwnedPasswords
}  // namespace shadow
