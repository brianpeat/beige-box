/*
 *  guest_printing.h - Beige Box: what the old Mac is printing (see guest_printing.cpp)
 */

#ifndef GUEST_PRINTING_H
#define GUEST_PRINTING_H

#include <string>

// Is a program printing now? True between the pages of programs that print each page as
// a document of its own. title: the document's window, program: its name (Mac Roman).
// Call it on the emulated Mac's thread.
extern bool GuestIsPrinting(std::string &title, std::string &program);

#endif
