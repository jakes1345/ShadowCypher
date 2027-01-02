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

// What `nmcli -t -f TYPE,STATE,CONNECTION device` says, in a sentence.
// online is set to whether there is a connection at all.
QString network(const QString& nmcli, bool* online);

// The guide has been seen: it does not open by itself again. The file is the
// one the earlier guide wrote, so an account that has seen that is left alone.
QString stampFile();
bool seen();
bool setSeen();

} // namespace Machine
