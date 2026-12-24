/*
 *  host_menus.h - Beige Box: the old program's menus in the host's menu bar
 *
 *
 *  Basilisk II (C) 1997-2008 Christian Bauer
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#ifndef HOST_MENUS_H
#define HOST_MENUS_H

#include <string>
#include <vector>

struct M68kRegisters;

struct host_menu_item {
	std::string text;			// MacRoman
	bool enabled, separator;
	uint8 mark, key, style;
	int submenu;				// Menu ID, or 0
};

struct host_menu {
	int id;
	std::string title;			// MacRoman
	bool enabled;
	bool custom;				// The program draws this menu itself
	std::vector<host_menu_item> items;
};

// The menus of the program in front, as they were last seen. The counter goes up
// when something about them changes.
extern const std::vector<host_menu> &HostMenus(void);
extern const host_menu *HostMenuWithID(int id);		// Submenus too; NULL if there's none
extern int HostMenusChanges(void);

extern void HostMenusSet(bool on);
extern void HostMenusRefresh(void);					// Let the program bring its menus up to date
extern void HostMenusChoose(int id, int item);		// Items count from 1
extern void HostMenusTick(void);					// 60 times a second
extern void HostMenusReset(void);					// The old Mac restarted

extern void HostMenusGNEFilter(const M68kRegisters *r);	// From our GetNextEvent filter
extern bool HostMenusSelect(M68kRegisters *r);		// From our MenuSelect(); true = d0 is its result

#endif
