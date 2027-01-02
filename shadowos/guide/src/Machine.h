#pragma once
#include <QString>

// What the guide has to know about the machine it is shown on.
namespace Machine {

// Running from the stick, where nothing is kept.
bool live();

// The password made up for this live session; empty on an installed system.
QString livePassword();

// The mode the machine is in: "normal" unless another one is on record.
QString mode();

// Everything goes through Tor in this mode, or not at all.
bool throughTor();

// The Tor firewall stands, and Tor has not been told how to connect yet: how a
// live system starts.
bool torWaits();

// Tor Browser is on the machine, and need not be downloaded first.
bool hasTorBrowser();

// What `nmcli -t -f TYPE,STATE,CONNECTION device` says, in a sentence.
// online is set to whether there is a connection at all.
QString network(const QString& nmcli, bool* online);

// How far Tor is, out of a line of shadow-connect's ("45 Loading relay
// descriptors"); -1 for any other line.
int torPercent(const QString& line);

// The guide has been seen: it does not open by itself again. The file is the
// one the earlier guide wrote, so an account that has seen that is left alone.
QString stampFile();
bool seen();
bool setSeen();

// Where the machine's own files are looked for. For the tests: "" is the
// machine itself.
void setRoot(const QString& root);

} // namespace Machine
