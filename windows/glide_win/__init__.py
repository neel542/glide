"""Glide for Windows: type a request, and Glide reads the front window and does it."""
import sys

# UI Automation is called from worker threads that wait on queues and never pump window messages. In COM's default
# single-threaded apartment such a thread can hang inside the first UI Automation call, so every thread joins the
# multithreaded one. This must be set before anything imports comtypes, which reads it then.
sys.coinit_flags = 0
