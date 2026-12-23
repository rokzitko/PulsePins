#!/usr/bin/env python3

import pp
import pptool

p = pptool.pptool()
p.init()
elements = pp.Sequence()
c = 1
v = (1 << (pp.WIDTH_DATA - 1)) | 0b11
elements.push_back(pp.el(c, v))
elements.push_back(pp.el(0))
p.send_and_check(elements)
