// shadowos-guide: the window that shows somebody new how to use ShadowOS.
//
//   shadowos-guide           how the desktop starts it: opens unless this
//                            account has closed it before
//   shadowos-guide --again   from the key, the bar or the menu: always opens
//
// It draws with the processor alone and needs no terminal, so it is there on a
// computer where either of those does not work.
#include <QApplication>
#include <cstdio>
#include "Guide.h"
#include "Machine.h"

int main(int argc, char* argv[]) {
    bool again = false;
    for (int i = 1; i < argc; ++i) {
        const QByteArray arg(argv[i]);
        if (arg == "--again") {
            again = true;
        } else {
            std::fprintf(stderr, "usage: shadowos-guide [--again]\n");
            return 2;
        }
    }
    if (!again && Machine::seen()) return 0;

    QApplication app(argc, argv);
    app.setApplicationName("ShadowOS Guide");
    // The Wayland app id; the desktop's window rule and the tests match on it.
    app.setDesktopFileName("shadowos-guide");

    Guide guide;
    guide.show();
    const int status = app.exec();
    // Only now: a guide that could not open, or went down with the desktop,
    // comes back at the next start.
    if (status == 0 && guide.closedByUser() && !Machine::setSeen())
        std::fprintf(stderr, "shadowos-guide: cannot write %s\n", qPrintable(Machine::stampFile()));
    return status;
}
