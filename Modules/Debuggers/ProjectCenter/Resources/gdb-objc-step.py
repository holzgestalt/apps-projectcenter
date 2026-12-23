# GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html
#
# Copyright (C) 2026 Free Software Foundation
#
# This file is part of GNUstep.
#
# This application is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public
# License as published by the Free Software Foundation; either
# version 2 of the License, or (at your option) any later version.
#
# This application is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
# Library General Public License for more details.
#
# You should have received a copy of the GNU General Public
# License along with this library; if not, write to the Free
# Software Foundation, Inc., 31 Milk Street #960789 Boston, MA 02196 USA.

# gdb's "step" for Objective-C with libobjc2.
#
# On arm64 Linux, gdb aborts when "step" enters objc_msgSend: its Objective-C
# support asks for the message's arguments with gdbarch_fetch_pointer_argument,
# which that architecture doesn't have. A breakpoint on objc_msgSend stops the
# step before that code runs; the method is then looked up in the program
# itself.
#
# This replaces only gdb's abbreviation "s", as the replacement needs "step"
# itself. ProjectCenter sends "s" for the Step Into button and for a "step" typed
# in the console.
#
# As with gdb's own command, calls of functions without line information are
# stepped over.
import gdb

ARGUMENT_REGISTERS = {
    'aarch64': ('$x0', '$x1'),
    'i386:x86-64': ('$rdi', '$rsi'),
}
LOOKUP = ('((void *(*)(void *, void *))class_getMethodImplementation)'
          '(((void *(*)(void *))object_getClass)((void *)%s), (void *)%s)')


def address_of(name):
    symbol = gdb.lookup_minimal_symbol(name) if hasattr(gdb, 'lookup_minimal_symbol') else None
    try:
        return int(symbol.value().address if symbol else gdb.parse_and_eval('(long)&' + name))
    except gdb.error:
        return None


def has_lines(address):
    line = gdb.find_pc_line(address)
    return line.symtab is not None and line.line > 0


def after_prologue(address):
    """The address where a breakpoint on the function would stop."""
    function = gdb.block_for_pc(address)
    function = function.function if function else None
    if function is not None:
        table = function.symtab.linetable()
        end = gdb.block_for_pc(address).end
        lines = sorted(entry.pc for entry in table if address < entry.pc < end)
        if lines:
            return lines[0]
    return address


class Stop(gdb.Breakpoint):
    """A breakpoint of the step itself, which isn't announced or listed."""

    def __init__(self, address):
        super().__init__('*%d' % address, internal=True)
        self.silent = True
        self.thread = gdb.selected_thread().num
        self.hit = False

    def stop(self):
        self.hit = True
        return True


def alive():
    thread = gdb.selected_thread()
    return thread is not None and thread.is_valid()


def run_to(address, frame=None):
    """Continues to address, in the given frame. False if something else, such
    as a breakpoint of the user, stopped the program first."""
    stop = Stop(address)
    try:
        while True:
            stop.hit = False
            gdb.execute('continue', to_string=True)
            if not alive() or not stop.hit:
                return False
            if frame is None or gdb.selected_frame() == frame:
                return True
    finally:
        if stop.is_valid():
            stop.delete()


def plain_step():
    gdb.execute('step', to_string=True)


def step_once(send):
    """One step. Returns whether the program is where the step should end."""
    stop = Stop(send)
    try:
        plain_step()
    finally:
        if stop.is_valid():
            stop.delete()
    if not alive() or not stop.hit:
        return True

    registers = ARGUMENT_REGISTERS[gdb.selected_frame().architecture().name()]
    receiver, selector = (int(gdb.parse_and_eval('(long)' + r)) for r in registers)
    caller = gdb.selected_frame().older()
    if receiver:
        method = int(gdb.parse_and_eval(LOOKUP % (receiver, selector)).cast(
            gdb.lookup_type('long')))
        if has_lines(method):
            run_to(after_prologue(method))
            return True
    # Nothing to show: go on behind the message.
    return not run_to(caller.pc(), caller)


def step():
    send = address_of('objc_msgSend')
    frame = gdb.selected_frame()
    if send is None or frame.architecture().name() not in ARGUMENT_REGISTERS:
        plain_step()
        return
    start = frame.find_sal()
    # A line can send several messages.
    for _ in range(1000):
        if step_once(send):
            return
        frame = gdb.selected_frame()
        sal = frame.find_sal()
        if sal.symtab is None or sal.line != start.line or sal.symtab != start.symtab:
            if sal.pc == frame.pc():
                return


class StepCommand(gdb.Command):
    """Step program until it reaches a different source line.
Usage: s [N]
Argument N means step N times (or till program stops for another reason)."""

    def __init__(self, name):
        super().__init__(name, gdb.COMMAND_RUNNING)

    def invoke(self, argument, from_tty):
        if not alive():
            raise gdb.GdbError('The program is not being run.')
        for _ in range(int(gdb.parse_and_eval(argument)) if argument else 1):
            step()
            if not alive():
                return
        gdb.execute('frame')


gdb.execute('skip -gfi */libobjc2/*', to_string=True)
StepCommand('s')
