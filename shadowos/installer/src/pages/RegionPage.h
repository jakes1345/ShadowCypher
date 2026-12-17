#pragma once
#include <QComboBox>
#include <QLineEdit>
#include <QWidget>
#include "../InstallState.h"

// Keyboard, language and time zone. The keyboard comes first in the installer
// because the passwords on the next pages are typed with it.
class RegionPage : public QWidget {
    Q_OBJECT
public:
    explicit RegionPage(InstallState* state, QWidget* parent = nullptr);
    bool validate();
    void save();

private:
    void fillVariants();
    void applyKeyboard();

    InstallState* m_state;
    QComboBox*    m_layout;
    QComboBox*    m_variant;
    QLineEdit*    m_tryOut;
    QComboBox*    m_locale;
    QComboBox*    m_timezone;
};
