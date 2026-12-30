#!/bin/sh
# Minimal MIPS32 ELF with a PT_MIPS_ABIFLAGS header, not an executable.
make_mips_elf() {
  LC_ALL=C awk -v arch="$1" -v abi="$2" '
    BEGIN {
      le=(arch=="mipsle")
      b[0]=127; b[1]=69; b[2]=76; b[3]=70
      b[4]=1; b[5]=le?1:2; b[6]=1
      b[16+!le]=2; b[18+!le]=8; b[20+3*!le]=1
      b[28+3*!le]=52; b[40+!le]=52; b[42+!le]=32; b[44+!le]=1
      b[52+3*le]=112; b[52+3*!le]=3; b[56+3*!le]=84; b[68+3*!le]=24
      b[86]=32; b[91]=abi
      for(i=0;i<108;i++) printf "%c",b[i]+0
    }'
}
