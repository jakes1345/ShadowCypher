#pragma once
#include <QString>
#include <QWidget>

class FinishPage : public QWidget {
    Q_OBJECT
public:
    explicit FinishPage(bool success, bool encrypted, const QString& error, QWidget* parent = nullptr);
};
