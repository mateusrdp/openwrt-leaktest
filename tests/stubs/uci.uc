'use strict';

// Stand-in for the router's uci module, loaded by require('uci') (a plain
// script returning the module object, as require() expects). The ISP
// networks come from $STATE/isp_asn, one per line.

import { readfile } from 'fs';

return {
	cursor: function() {
		return {
			get: function(config, section, option) {
				if (config != 'leaktest' || section != 'main' || option != 'isp_asn')
					return null;
				const text = readfile(`${getenv('STATE')}/isp_asn`);
				return text ? filter(split(trim(text), '\n'), length) : null;
			}
		};
	}
};
