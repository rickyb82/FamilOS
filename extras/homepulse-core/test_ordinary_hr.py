import ctypes as C
import struct
import unittest
from collections import Counter
import worker

class OrdinaryHeartTests(unittest.TestCase):
 def test_copies_verified_48byte_callback_and_keeps_good_zero_quality(self):
  raw=C.create_string_buffer(48);struct.pack_into('<Qi',raw,0,1700000000,-60)
  struct.pack_into('<IHH',raw,16,75,44,55);raw[24]=2;raw[25]=1
  struct.pack_into('<i',raw,28,12345);struct.pack_into('<bbbb',raw,32,-4,0,-1,-1);raw[36]=255
  callback,outputs,errors=worker._heart_capture(Counter());callback(None,C.addressof(raw))
  C.memset(C.addressof(raw),0,48)
  self.assertEqual(errors,[]);self.assertEqual(outputs[0]['heart_rate_bpm'],75)
  self.assertEqual(outputs[0]['timestamp_utc_seconds'],1700000000)
  self.assertEqual(outputs[0]['quality_raw'],0);self.assertEqual(outputs[0]['pqi_raw'],-4)
  self.assertEqual(outputs[0]['measurement_duration_minutes_raw'],-1)
  self.assertEqual(outputs[0]['ibi_quality_raw'],255)
 def test_invalid_pointer_and_bound_never_release_incomplete_values(self):
  callback,outputs,errors=worker._heart_capture(Counter());callback(None,None)
  self.assertEqual(outputs,[]);self.assertEqual(errors,['Null native heart output'])
if __name__=='__main__':unittest.main()
