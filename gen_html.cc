#include <iostream>
#include <regex>
#include <fstream>
#include <sstream>
#include <map>
#include <vector>
#include <unistd.h>
#include <boost/program_options.hpp>
#include "pipeline_record.hh"

using namespace std;

/* the template lives next to the gen_html binary, so it is found from any cwd
 * (opening it relative to cwd silently emitted a bare `var tableData = ...').
 * /proc/self/exe on Linux; argv[0]'s directory elsewhere (macOS) */
static string argv0;
static string template_path() {
  char buf[4096];
  ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  string exe = (n > 0) ? string(buf, n) : argv0;
  const size_t sl = exe.rfind('/');
  if(sl == string::npos) {
    return "traceTemplate.html";
  }
  return exe.substr(0, sl + 1) + "traceTemplate.html";
}

/* a string as a JSON string literal */
static string js(const string &in) {
  string o = "\"";
  for(char c : in) {
    if(c == '"' or c == '\\') {
      o += '\\';
      o += c;
    }
    else if(static_cast<unsigned char>(c) < 0x20) {
      o += ' ';
    }
    else {
      o += c;
    }
  }
  return o + "\"";
}

static void read_template(list<string> &pre, list<string> &post) {
  string line, path = template_path();
  fstream in(path);
  bool use_pre = true;
  if(!in.is_open()) {
    cerr << "can't open template " << path << "\n";
    exit(-1);
  }
  //var tableData = {}
  while(getline(in, line)) {
    if(regex_search(line, regex("var tableData"))) {
      use_pre = false;
      continue;
    }
    if(use_pre) {
      pre.push_back(line);
    }
    else {
      post.push_back(line);
    }

  }
  if(use_pre) {
    cerr << path << " has no `var tableData' placeholder\n";
    exit(-1);
  }
}


int main(int argc, char *argv[]) {
  namespace po = boost::program_options;
  argv0 = argv[0];
  string fname, oname;
  size_t len = 0, start = 0;
  try {
    po::options_description desc("options");
    desc.add_options()
      ("in,i", po::value<string>(&fname), "input dump")
      ("out,o", po::value<string>(&oname), "html out")
      ("start,s", po::value<size_t>(&start)->default_value(1UL<<20), "first macro-instruction (1-based)")
      ("len,l", po::value<size_t>(&len)->default_value(512), "macro-instructions to show")
      ;
       po::variables_map vm;
       po::store(po::parse_command_line(argc, argv, desc), vm);
       po::notify(vm); 
  }
  catch(po::error &e) {
    std::cerr <<"command-line error : " << e.what() << "\n";
    return -1;
  }
  list<string> pre, post, ops;
  pipeline_reader r;
  read_template(pre, post);
  try {
    r.read(fname);
  }
  catch(...) {
    cout << "exception occured loading " << fname << "\n";
    exit(-1);
  }
    
  /* the records are retired uops in order.  A macro-instruction (a 68k
   * instruction, or a uisa word) is the run of them up to one with `last';
   * its row shows the macro's disassembly (from its first uop that is not
   * millicode), then one row per uop: its text and its pipeline events.
   * As the P4 pipetrace's uop view (x86 instruction, then its uops). */
  size_t cnt = 0;
  cout << "Start at " << start << " and complete at " << len+start << "\n";
  vector<const pipeline_record *> grp;
  auto emit = [&]() {
    if(grp.empty()) {
      return;
    }
    ++cnt;
    if(cnt >= start and cnt < start + len) {
      const pipeline_record *m = grp.front();
      for(const pipeline_record *r : grp) {
	if(not r->mc) {
	  m = r;
	  break;
	}
      }
      bool flt = false;
      stringstream ss;
      ss << "{\"pc\":\"" << hex << m->pc << dec << "\",\"str\":" << js(m->disasm) << ",uops:[";
      for(size_t k = 0; k < grp.size(); k++) {
	const pipeline_record &rec = *grp[k];
	flt = flt or rec.faulted;
	ss << (k ? "," : "") << "{\"uuid\":\"" << rec.uuid << "\",\"pc\":\"" << hex << rec.pc << dec
	   << "\",\"str\":" << js(rec.uop) << ",\"mc\":" << (rec.mc ? 1 : 0)
	   << ",\"faulted\":" << (rec.faulted ? 1 : 0) << ",\"events\":{";
	/* the letters of each cycle, in order: a cycle with several events has
	 * several letters.  No fetch cycle is 0: the 68k front end's uops (fe.sv)
	 * carry none */
	map<uint64_t, string> ev;
	if(rec.fetch_cycle != 0) {
	  ev[rec.fetch_cycle] += 'F';
	}
	ev[rec.alloc_cycle] += 'A';
	/* memory-pipe stage events:
	 *   Q LSU entry   S LSU issue (address pass; again after a wake)
	 *   H port-2 hit  V port-2 store->load forward  M port-2 miss (to the MQ)
	 *   B blocked: miss   X blocked: MQ store   W blocked: LSU store   D blocked: LSU store data
	 *   U blocked: uncached, not yet at the ROB head
	 *   K wakeup      P port-1 (MQ) data return   Z store data captured */
	for(const auto &e : rec.events) {
	  ev[e.first] += e.second;
	}
	ev[rec.complete_cycle] += 'C';
	ev[rec.retire_cycle] += 'R';
	const char *sep = "";
	for(const auto &e : ev) {
	  ss << sep << "\"" << e.first << "\":\"" << e.second << "\"";
	  sep = ",";
	}
	ss << "}}";
      }
      ss << "],\"faulted\":" << (flt ? 1 : 0) << "}";
      ops.push_back(ss.str());
    }
    grp.clear();
  };
  for(auto &rec : r.get_records()) {
    grp.push_back(&rec);
    if(rec.last) {
      emit();
    }
    if(cnt >= start + len) {
      break;
    }
  }
  emit();
  std::ofstream o(oname);
  for(auto &l : pre) {
    o << l << "\n";;
  }
  o << "var tableData = [";
  for(auto it = ops.begin(), E = ops.end(); it != E; ++it) {
    string &s = *it;
    o << s;
    if(std::next(it) != E) {
      o << ",";
    }
  }
  o << "]\n";
  for(auto &l : post) {
    o << l << "\n";
  }
  return 0;
}
