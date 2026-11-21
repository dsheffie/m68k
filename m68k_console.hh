/* B3 (docs/FE68K.md, Milestone 2): ooo_core --q800's console script, the
 * testbench's copy of q800sim's (~/code/q800sim main.cc, --console-script).
 * Same file syntax:
 *   expect TEXT       wait until TEXT shows up in the console output
 *   send TEXT         type TEXT into the SCC's channel A receiver
 *   wait N            let N instructions pass
 *   quit              end the run
 *   on TEXT => KEYS   whenever TEXT shows up, type KEYS ondelay instructions
 *                     later (independent of the sequence above)
 *   ondelay N         the delay of the 'on' rules (default 100000000)
 *   # ...             a comment
 * with \r \n \t \e \\xNN escapes in the arguments.  'expect' matches the
 * output with escape sequences and control characters turned into a space
 * and runs of spaces collapsed, as q800sim's does.
 *
 * Time is the reference's instruction count (m68k_ref::icnt, q800sim's
 * cpu.icnt: the board's clock), and the script is polled where q800sim polls
 * it: before each step (here: after the previous one) whose instruction count
 * is a multiple of 1024.  The output comes from the board's on_tx, which the
 * reference's device writes drive (the reference makes them on the board when
 * it steps the instruction), so the text, the polls and the keys all follow
 * the reference's instruction count, as in q800sim.  The keys reach the RTL
 * only through device reads, which are replayed to the reference.
 *
 * Not carried over: q800sim's stdin console input (every 65536 instructions:
 * nondeterministic). */
#ifndef __m68k_console_hh__
#define __m68k_console_hh__

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <string>
#include <utility>
#include <vector>

class m68k_console {
public:
  /* the script's steps and 'on' rules */
  std::vector<std::pair<std::string, std::string>> script, rules;
  uint64_t rule_delay = 100000000;
  size_t script_pc = 0;
  bool quit = false;
  uint64_t quit_icnt = 0;
  /* every byte transmitted (the raw console output: --console-out) */
  FILE *out = nullptr;

  bool load(const std::string &path) {
    FILE *f = fopen(path.c_str(), "r");
    if(f == nullptr) {
      perror(path.c_str());
      return false;
    }
    char line[1024];
    while(fgets(line, sizeof line, f)) {
      std::string l = line;
      while(not l.empty() and (l.back() == '\n' or l.back() == '\r')) {
	l.pop_back();
      }
      if(l.empty() or l[0] == '#') {
	continue;
      }
      const size_t sp = l.find(' ');
      const std::string op = l.substr(0, sp), arg = (sp == std::string::npos) ? "" : l.substr(sp + 1);
      std::string un;
      for(size_t k = 0; k < arg.size(); k++) {
	if(arg[k] == '\\' and k + 3 < arg.size() and arg[k + 1] == 'x') {
	  un += static_cast<char>(strtol(arg.substr(k + 2, 2).c_str(), nullptr, 16));
	  k += 3;
	}
	else if(arg[k] == '\\' and k + 1 < arg.size()) {
	  const char e = arg[++k];
	  un += (e == 'r') ? '\r' : (e == 'n') ? '\n' : (e == 't') ? '\t' : (e == 'e') ? '\033' : e;
	}
	else {
	  un += arg[k];
	}
      }
      if(op == "on") {
	const size_t arrow = un.find(" => ");
	if(arrow == std::string::npos) {
	  fprintf(stderr, "%s: 'on' needs TEXT => KEYS\n", path.c_str());
	  fclose(f);
	  return false;
	}
	rules.push_back({un.substr(0, arrow), un.substr(arrow + 4)});
	continue;
      }
      if(op == "ondelay") {
	rule_delay = strtoull(un.c_str(), nullptr, 0);
	continue;
      }
      script.push_back({op, un});
    }
    fclose(f);
    for(auto &r : rules) {
      rule_max = std::max(rule_max, r.first.size());
    }
    return true;
  }

  /* the board's on_tx: one byte of console output */
  void tx(uint8_t ch) {
    if(out != nullptr) {
      fputc(ch, out);
      fflush(out);
    }
    if(esc == 1) {
      esc = (ch == '[') ? 2 : (ch == '(' or ch == ')') ? 3 : 0;
      return;
    }
    if(esc == 2) {
      if(ch >= 0x40 and ch <= 0x7e) {
	esc = 0;
      }
      return;
    }
    if(esc == 3) {
      esc = 0;
      return;
    }
    if(ch == 0x1b) {
      esc = 1;
      put_space();
      return;
    }
    if(ch < 0x20 or ch == ' ') {
      put_space();
      return;
    }
    seen += static_cast<char>(ch);
    if(seen.size() > 65536) {
      seen.erase(0, 32768);
    }
    seen_on += static_cast<char>(ch);
    if(seen_on.size() > 65536) {
      seen_on.erase(0, 32768);
    }
  }

  bool active() const { return not rules.empty() or script_pc < script.size(); }

  /* q800sim's per-step poll, before the step at instruction icnt: keys go to
   * type(keys).  Returns false once the script quits */
  template <class T> bool poll(uint64_t icnt, T type) {
    if(quit) {
      return false;
    }
    if(not rules.empty() and (icnt & 0x3ff) == 0) {
      size_t best = std::string::npos, which = 0;
      for(size_t k = 0; k < rules.size(); k++) {
	const size_t at = seen_on.find(rules[k].first);
	if(at != std::string::npos and (best == std::string::npos or at < best)) {
	  best = at;
	  which = k;
	}
      }
      if(best != std::string::npos) {
	seen_on.erase(0, best + rules[which].first.size());
	rule_sends.push_back({icnt + rule_delay, rules[which].second});
	fprintf(stderr, "[on: saw \"%s\" at %llu]\n", rules[which].first.c_str(), static_cast<unsigned long long>(icnt));
      }
      else if(seen_on.size() >= rule_max) {
	seen_on.erase(0, seen_on.size() - (rule_max - 1));
      }
      while(not rule_sends.empty() and icnt >= rule_sends.front().first) {
	type(rule_sends.front().second);
	rule_sends.pop_front();
      }
    }
    if(script_pc < script.size() and (icnt & 0x3ff) == 0) {
      auto &st = script[script_pc];
      if(st.first == "expect") {
	const size_t at = seen.find(st.second);
	if(at != std::string::npos) {
	  seen.erase(0, at + st.second.size());
	  script_pc++;
	  fprintf(stderr, "[script %zu: saw \"%s\" at %llu]\n", script_pc, st.second.c_str(),
		  static_cast<unsigned long long>(icnt));
	}
	else if(not st.second.empty() and seen.size() >= st.second.size()) {
	  seen.erase(0, seen.size() - (st.second.size() - 1));
	}
      }
      else if(st.first == "send") {
	type(st.second);
	script_pc++;
      }
      else if(st.first == "wait") {
	if(wait_until == 0) {
	  wait_until = icnt + strtoull(st.second.c_str(), nullptr, 0);
	}
	if(icnt >= wait_until) {
	  wait_until = 0;
	  script_pc++;
	}
      }
      else if(st.first == "quit") {
	fprintf(stderr, "[script %zu: quit at %llu]\n", script_pc + 1, static_cast<unsigned long long>(icnt));
	quit = true;
	quit_icnt = icnt;
	return false;
      }
      else {
	script_pc++;
      }
    }
    return true;
  }

private:
  std::string seen, seen_on;
  std::deque<std::pair<uint64_t, std::string>> rule_sends;
  uint64_t wait_until = 0;
  size_t rule_max = 0;
  int esc = 0;   /* 0 text, 1 after ESC, 2 in CSI, 3 charset select */
  void put_space() {
    if(not seen.empty() and seen.back() != ' ') {
      seen += ' ';
    }
    if(not seen_on.empty() and seen_on.back() != ' ') {
      seen_on += ' ';
    }
  }
};

#endif
